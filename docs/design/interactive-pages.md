# Pages: interactive pages, chat and the page agent

**Status:** Built 2026-12-05 (#1009), all four phases of §9 in one change; §15
says where the build departs from this proposal. Proposal of 2026-12-04, written
from client feedback (a "Use Case Navigator" POC), the wish to host review UIs such as Plannotator and Martian
Explainer inside Flow, and design sessions with an agent that draws while you
talk. The direction was walked through with the product owner on 2026-12-04;
§14 records each decision, §12 what is still open.

A workflow can publish a page that runs JavaScript, and a page can hold a
conversation: everyone who has the page's password (clients included) talks to
one long-lived agent session, which answers in a chat and draws on a canvas next
to it. The hard part is not the feature. Every piece of it opens a door from the
internet into a system that holds agents, credentials and worker capacity, so
most of this document is about keeping those doors narrow.

## 1. Why

The feedback, in short: a teammate built a navigator where someone describes a
business problem and Flow answers which workflows solve it. It works from Slack. The
next step, a web page where you type the problem and Flow answers live, hit three
limits:

1. `share_asset` pages are static. `/share/:token/raw` is served with
   `Content-Security-Policy: sandbox`: no script runs, no form submits.
2. An Incoming webhook trigger accepts signed JSON only. A browser page cannot
   hold the secret, and a plain form cannot post JSON with a signature.
3. A page cannot read a run's status or output. `/api/v1` takes the session
   cookie; programmatic access needs a person's token (`amcp_`, `aoat_`).

The workaround is a local Node app that holds the teammate's personal MCP token,
creates a card in a column bound to the workflow, polls the run and reads
`answer.json` with `read_asset`. The app lives outside Flow, and sharing it means
exposing it (ngrok) with no access control and no rate limit. That workaround is
the threat model of this document made concrete: a personal token with access to
every company the person belongs to, behind a public URL.

More uses want the same mechanism:

- **Design sessions.** Brainstorm a technical design with an agent, or discuss a
  UI with a client, and see it drawn as you talk: a chat on one side, a canvas the
  agent redraws on the other, with every version kept.
- **Review UIs.** [Plannotator](https://plannotator.ai) (plan and diff review) and
  [Martian Explainer](https://github.com/evilmartians/martian-explainer) (`/mex`,
  review of an agent's change by aspects) are local web apps: the agent starts a
  server, a person annotates in the browser, and the annotations go back to the
  agent. Inside a Flow container nobody can open that browser today.
- **Explainers, dashboards, calculators.** Pages that need JavaScript but no
  backend: a Mermaid diagram, a chart, a client-side calculator.
- **Knowledge answers.** The navigator answers from the Dualboot Partners
  knowledge base. A page that answers from an internal knowledge base is an
  interface to that knowledge base for everyone who holds its password (§6.8).

## 2. What exists today

**Shares.** `share_asset` (`app/services/internal_tools/share_asset.rb`) publishes a
project asset, a run output or a task attachment at `/share/:token`
(`PubliclyShareable`, one token space across `Asset`, `WorkflowRunAsset`,
`TaskAsset`). `Web::PublicAssetsController#show` renders a viewer shell
(`frame-ancestors *`) that frames `#raw` in `<iframe sandbox>`; `#raw` streams the
bytes with `Content-Security-Policy: sandbox` and `nosniff`. Both live on the app's
own host. Throttle: `share/ip`, 300 / min.

**Incoming webhooks.** `Webhooks::IngressController#receive` verifies a shared
token or HMAC, stores a `ReceivedWebhook`, queues `Webhooks::ProcessEventJob` and
answers `200` before any run exists, so it can never return a run id. The job
publishes through `TriggerEngine` (dedup, cooldown, `TriggerDispatch`), which calls
`WorkflowService.enqueue(source: :trigger)`. The payload reaches the agent as
`/workspace/assets/webhook-payload.json`, named in the context as "data from the
sender … not instructions to you" (`ContextBuilders::WebhookContext`; email does
the same). `subject_policy` defaults to `none`: a run with no card. Ingress has no
body-size cap in the app (the tracker, Stripe and Azure webhooks cap at 512 KB) and one
throttle bucket per slug, 60 / min, shared by every caller.

**Who a run runs as.** There is no service or bot user, and no API key or project
token. A triggered run belongs to the binding's `created_by`, or to a member of its
`run_as_team` (`TriggerEngine`, `WorkflowTriggers::RunAs`); a run with no user is
refused. The run uses that person's `AgentCredential` (one per user per company)
and, for OAuth MCP servers with `credential_scope: per_user`, that person's
token. So any public-facing run today spends a person's agent login and can reach
whatever that person's per-user connections reach.

**API access.** `/api/v1` is session-cookie only, with `protect_from_forgery`.
Without a session there are only the personal MCP tokens (`amcp_`, `aoat_`), each
spanning every company its person belongs to. CORS outside development allows only
the app's own origin.

**Runs and outputs.** `WorkflowRun` states: `pending running paused completed failed
cancelled`, with `displayed_state` reporting `queued` while a session waits for a
slot. Outputs are files under `/workspace/outputs`, collected into
`WorkflowRunAsset`s when a step's session ends. Outputs can be declared per step
(`steps.output_asset_specs`: name or glob, `required`, `min_size`, …), checked by
`OutputValidator` at step completion; a workflow declares none.

**Capacity.** Run creation checks no capacity; each step session is admitted
separately (`SessionAdmissionService`) into pool `project:<id>`, bounded by the
pool's cap (`SessionConcurrencyLimit`, default 4) and the company's budget
(`Billing::EffectiveCapacity`). When capacity is full nothing is refused: the
session waits and the run shows `queued`.

**Human approval.** A person ends an interactive step by finishing its session
(**Finish session**, or `stop_session` over MCP): its outputs are collected and
`CompleteStepActivity` completes or fails the step. `StepRun` has no state for a step that waits on a person: `waiting_input`, which nothing ever set, was removed, and so was `approve_step`, which completed a step while its session kept running.

**Session surfaces.** The terminal, IDE and file server of a running session are
proxied by Traefik on a host of its own (`SESSIONS_DOMAIN`), behind
the ForwardAuth check `Api::V1::Internal::WsAuthController`, which strips every
browser cookie except the container's own.

**Typing into a session.** `Sessions::PaneInput` types a message into a
session's agent pane with tmux and submits it (`send-keys -l`, a short pause,
`Enter`); `Sessions::AuthPause` and `Sessions::Checks::TurnEnd` use it today.
`TurnEndDetector` reads from the pane's screen whether the agent's turn has
ended; `TurnEnd` confirms it over two passes of the once-a-minute monitor
(`CONFIRM_AFTER`, 50 s) before it types a reminder into an automatic session.

**Session lifetime.** A session's container lives at most 23 hours. Interactive
sessions and interactive workflow steps can be suspended and restored
([session-suspend-restore.md](./session-suspend-restore.md)).

**Services beside the app.** `runner-relay` is a Go service in this repository
with an image of its own (`runner-relay/Dockerfile`, built and pushed to GHCR by
`images.yml`, a compose service in local development). It verifies tickets the
app signs with a shared HMAC key (`RUNNERS_RELAY_TICKET_KEY` in the app,
`RUNNER_RELAY_TICKET_KEY` in the relay), calls the app's internal API with a
bearer (`RUNNERS_RELAY_INTERNAL_TOKEN`) and listens on Redis
channels. `otlp-ingest` is another image of its own.

**Live updates in the app.** The app pushes updates to its own screens over
ActionCable (`useInertiaCableStream`).

**Limits elsewhere.** Email triggers count inbound mail per inbox and per sender in
the database and trip per-inbox and deployment breakers
(`EmailTriggers::Receiver`, `ReplySender`, `DeliveryEvents`): the closest pattern to
what a page with chat needs.

## 3. Terms and kinds of page

The words this document uses (decided 2026-12-04, §14):

- **Page.** What lives at `<id>.aixle.page`: its content, every version of it,
  and its password. It needs no session to be shown.
- **Chat.** A setting of a page: when it is on, the page shows a chat beside its
  content and visitors can talk to an agent. A person turns it on, or a step
  a person gave `page_chat_enable` (§6.5).
- **Page agent.** The interactive session that answers a page's chat and
  redraws its content. A page has none or one at a time; it starts on the
  first message, suspends and wakes (§6.5).
- **Author step.** The workflow step or session that made the page, if one did.
  It is an ordinary step or session with a page tool; nothing else about it
  changes.

| Kind | Runs JS | Talks to Flow | Who opens it | Example |
| --- | --- | --- | --- | --- |
| **Static share** (today) | no | no | anyone with the link | a report, a table |
| **Page**, chat off | yes | no | anyone with the page's password; members from Flow | Mermaid explainer, chart, calculator, an exported `/mex` review, a design an agent wrote |
| **Page**, chat on | yes | its page agent, through the chat and the canvas | anyone with the page's password, clients included; members from Flow | Use Case Navigator, design session, knowledge answers, live demo |
| **Review** | yes | sends feedback to the interactive session that opened the review, or holds the board task of the automatic step that opened it until a member closes it (§6.9) | anyone the page is shared with; members from Flow | Flow-native plan review, annotation of a generated document |

One more thing is not a published page at all: a **live app**, a web UI served by
a process inside a running session (Plannotator's and `/mex`'s own servers).
Members open it in Flow through the session surfaces that already serve the
terminal and the IDE (§6.10); visitors open it in a page's App tab (§6.5).

Each step down the table carries more risk, so each has its own switch, and the
cheaper ones ship first.

## 4. Decisions

1. **Pages that run JavaScript are served from `aixle.page`,** a registrable
   domain of their own (registered 2026-12-04), never from the app's host or a
   subdomain of it. One subdomain per page, the domain on the Public Suffix List.
   The app's host keeps serving static shares exactly as today.
2. **Every page is behind one password** (§6.3). Login `user`, a password Flow
   generates or the owner sets, and a link that opens the page without typing
   it. There is no open mode: every page spends the limits of the person who
   shares it.
3. **The page never holds a credential of Flow's.** No session cookie, no token,
   no webhook secret reaches the pages domain. The page's own password is the
   only secret there, and the page's scripts cannot read it.
4. **Flow sets every page's CSP, the agent does not.** Agent-written content can
   send data nowhere by default.
5. **A page's chat has one shared page agent** (§6.5). Everyone with the
   password talks to the same session and sees the same chat and canvas.
   The agent's memory is shared across visitors; that is accepted, and the
   password is the control.
6. **The session runs as the person who turns the page on,** on that person's
   agent credential, as triggered runs already do (§6.8). No service account.
7. **Everything a page agent can read, the page's password holders can
   get; whatever it can write, they can make it write.** Prompt injection is
   assumed to succeed, so the page's settings show what its agent reaches and
   say so. The page's owner chooses and answers for it; nobody acknowledges
   items for them and nothing is refused, the owner's personal connections
   included (decided 2026-12-04, §14).
8. **Visitor text never reaches the agent's terminal as keystrokes.** It is
   written to a file; Flow types only its own fixed prompt into the pane.
9. **The agent answers through a tool,** `page_reply`, not by being read off the
   screen: the answer reaches the page the moment it is given.
10. **No product limits for now.** Nothing caps a page's messages or its
    agent's turns; only technical guards stay (§6.7). The session holds one
    worker while it runs; that is accepted, and the enable screen says so.
11. **Who may talk on a page is a person's decision,** made on the page or
    once in the workflow (§6.5). A person turns a page's chat on in the UI, or
    gives a step `page_chat_enable`, which turns chat on for a page the step's
    run made, with the page agent set up from that same step. No agent tool
    changes the page agent's settings or the password. Updated 2026-12-05: a
    software factory makes hundreds of pages waiting for review, and nobody
    turns each one on by hand.
12. **Everything is off unless configured.** No pages domain configured → only
    static shares exist, exactly as today. Company and project settings gate each
    kind; the defaults are off. Updated 2026-12-07: the company setting is dropped,
    and the project's setting alone gates pages. Updated 2026-12-22: that one is
    dropped too, and the pages domain alone gates them (§15).
13. **Pages are served by `pages`, a service and image of its own** (Go, like
    `runner-relay`), never by the app (§6.2). The same image runs on our cluster,
    on a self-hosted install and in local development.
14. **Updates are pushed, not polled:** server-sent events from `pages` to
    visitors, ActionCable on Flow's own page screen (§6.2).
15. **A page with chat has three layers of interactivity** (§6.5): the canvas with
    Flow's canvas toolkit (comments on elements, choices and controls that become
    messages to the agent), a live app proxied from the session (Plannotator,
    `/mex`, a preview of what the agent builds), and the chat.
16. **What a page's agent must know ships with Flow** (§6.5): the `page_reply`
    tool's description, a context section only page sessions get, and a
    built-in `flow-canvas` skill, all in this repository and versioned with the
    release. Skills of the workflow's own add to them.
17. **A page's session suspends like any interactive session** (§6.5): after its
    lifetime (23 hours by default, shorter if the page's settings say so) or
    when a member presses Suspend in Flow, with the existing suspend and
    restore. Suspended, it holds no worker and the page stays readable. A
    message, the Wake button on the App tab, or Restore in Flow wakes it.
18. *(Superseded by 21 on 2026-12-04.)* ~~Any interactive step can open as a
    page; a new interactive session can be started as a page.~~ A page's chat is
    always its page agent's; a step or session works on a page through its
    pages input.
19. **An automatic step can publish a page and finish** (§6.5), when its
    instructions say so and it has the page tool. The page stays.
    If chat is turned on, by a person or by the step with `page_chat_enable`
    (decision 11), the first message starts the page agent,
    which lives by decision 17. Nobody talks to the step itself.
20. **Names** (§3): everything published on `aixle.page` is a **page**; **chat**
    is a setting of a page; the session that answers it is the **page agent**;
    the step that made a page is its **author step**. "Session page" is gone
    as a kind.
21. **Sessions gain one input and a few tools, nothing else** (§6.5). Pages
    become an input of every session, next to repositories and assets: a
    workflow (its base lists or a step) or a new session lists the pages it may
    **read** or **edit**, and page tools come with them. Workflows get no
    setting about answering pages. The page agent takes its agent, instructions,
    skills, tools, connectors, repositories (writable too), config items and
    assets from a workflow step the page refers to, by default its author step; the
    page keeps only its password, chat switch, brief and lifetime. A page agent
    never resumes the author step's conversation. (Amended 2026-12-06: the task
    access and the live app port were dropped, §15.)
22. **Reviews are pages open for feedback** (§6.9). A session opens a review
    on a page with `request_review`; anyone the page is shared with, visitors
    included, leaves feedback on the page, and members also on the page's
    screen in Flow and through their personal MCP. An interactive session gets the
    feedback as it comes; the first verdict, anyone's, closes the review, and
    so does its person in their own words.
    An automatic step opens the review and finishes: the board task waits on a
    review gate, not the session; a member's verdict closes the review, and
    the column's workflow runs again with the feedback. No session sleeps
    waiting for a review.

## 5. Threat model

**What we protect:** the session cookie and the people signed into Flow; the
company's credentials, repositories, integrations, config items and knowledge
sources a session can reach; worker capacity and the sharer's provider quota;
the deployment's capacity; the reputation of Flow's domains; what visitors type.

**Who attacks:** a password holder, or anyone a password or link leaked to,
directly or with a script; a crafted message that prompt-injects the agent; an
agent injected elsewhere (a repository, an email, a tracker issue) that now
writes a page or a canvas; a project member who publishes something they should
not; another site that tries to frame or call a page.

| # | Threat | Where | Mitigation |
| --- | --- | --- | --- |
| T1 | Page script reads or rides the Flow session (XSS, CSRF, same-site requests) | all JS kinds | Separate registrable domain (cross-site, so SameSite cookies never ride along); no Flow credential on the pages domain; per-page subdomain; the API's CSRF check stays (`Api::V1::ApplicationController` uses `protect_from_forgery`) |
| T2 | Phishing: page imitates the Flow login | all JS kinds | Not on a Flow host; `form-action 'none'`; `connect-src` closed for agent content; abuse report link; operator takedown |
| T3 | Agent content exfiltrates what the visitor sees or types | interactive, canvas | `connect-src 'none'`, `img-src` and `form-action` closed by Flow's CSP; the chat itself is Flow's code on another origin than the canvas (T13). Top-level navigation cannot be blocked by CSP, so this narrows the channel, it does not close it |
| T4 | `aixle.page` gets blocklisted (Safe Browsing) and takes Flow down with it | all JS kinds | Separate registrable domain; PSL entry so one page's verdict does not cover the rest; `noindex`; password on every page; page TTL; takedown |
| T5 | Prompt injection makes the agent leak a secret or internal data in its answer | chat | Decision 7: the page lists everything its agent reaches and the owner chooses it; a knowledge base is best given as a curated snapshot (§6.8) |
| T6 | Prompt injection makes the agent *act*: open a PR, post to Slack, write to a tracker, send email, share an asset | chat | Accepted as the owner's choice (decision 7): the page lists every write-capable tool and writable repository its agent has, in plain words; branch protection on a writable repository keeps pushes to reviewed branches |
| T7 | Cost abuse: a password holder floods the chat | chat | Password; one message in the agent at a time; flood guard and queue cap (§6.7); the owner sees use per page and can disable it at once. No usage cap (decision 10) |
| T8 | A password or access link is forwarded or leaks | all pages | Anyone with it is in, by design. Changing the password kills every link and every remembered browser at once (§6.3); limits stay on |
| T9 | Password guessed (owner-chosen passwords are weaker) | all pages | Minimum length; failed unlocks throttled per address and per page with a lockout (§6.3) |
| T10 | Access key ends up in logs (proxy, load balancer, Loki) | all pages | The link carries the key in the URL fragment, which browsers never send to a server (§6.3) |
| T11 | CSRF against a page's API: another site makes the visitor's browser post a message | chat | Every API call needs a custom header and `Sec-Fetch-Site: same-origin`; no CORS headers, so a cross-site script cannot send that header; the access cookie is `SameSite=Lax`, so it rides along on no cross-site POST |
| T12 | Visitor text drives the agent's CLI (slash commands such as `/exit`, control keys, a paste that submits early) | chat | Decision 8: visitor text goes into a file; the pane only ever receives Flow's fixed prompt |
| T13 | Canvas script attacks the chat (posts messages as the visitor, reads the transcript) | chat | Canvas on an origin of its own (`<id>-c.aixle.page`), reached by signed per-version URLs; `connect-src 'none'`; the chat's origin serves only Flow's code |
| T14 | A visitor reads what others asked, or steers the answers they get | chat | Accepted (decision 5) with a warning on the enable screen; only password holders reach the page; Reset starts a clean conversation |
| T15 | Editing a workflow changes what a page agent reaches without its owner noticing | chat | Accepted: the setup comes from the step, by design. The page's list of what visitors can reach is worked out from the step whenever it is shown, and workflow changes are in the workflow's history |
| T16 | An injected agent publishes a malicious interactive page | interactive | Interactive publishing needs a page tool on the step; password; origin isolated; CSP; TTL; takedown; every page records the session that published it (as shares already do) |
| T17 | What visitors type sits in Flow indefinitely | chat | Retention clock (§6.11); what to tell visitors is for legal to assess |
| T18 | A page's content submits a review by itself | review | The canvas, on its own origin, only proposes notes over `postMessage` to the page's shell or to its screen in Flow, which check the sender's window and exact origin; both are Flow's own code, and a review's notes and verdict are sent only when the reviewer presses Submit. A question goes to the chat at once, as `flow.send` does: it closes nothing |
| T19 | A live container app exposes an unauthenticated server (Plannotator remote mode binds `0.0.0.0` with no auth) | live app | Only reachable through Traefik's ForwardAuth gate (`Api::V1::Internal::WsAuthController`), never a public port |
| T20 | Agent text renders inside the app (the members' chat) and carries markup | Pages in Flow | Replies are Markdown through `rehype-sanitize` (the task-asset preview path) under the app's enforced CSP; no HTML in the chat (§6.6) |
| T21 | A signed canvas or page URL leaks | Pages in Flow, chat | Signed per page and version, expires within hours; it opens one snapshot read-only and reaches no API |
| T22 | The `pages` service is taken over | all pages | It holds no database credential, no app secret, read-only storage access; the most it can do is read published pages and post into page chats (§6.2) |
| T23 | A live app opens a route from the internet into a running container | chat | Only through `pages`, behind the page's password; only the live app port; only while the session runs; a ticket per page and port; an origin of its own (§6.5) |
| T24 | Canvas script sends messages the visitor did not write | chat | Accepted only from the page's own canvas frame; marked "via canvas" in the transcript; the queue cap and flood guard apply (§6.7) |
| T26 | An injected step turns chat on for its page and posts the link, opening a live agent to whoever reads it | chat | Only a step the workflow's author gave `page_chat_enable`; the page agent gets that step's setup and nothing more; the owner is told and the task's activity records it, with what visitors can reach; the step editor warns when the workflow has an external trigger; the owner turns chat off at once (§6.5) |
| T27 | A visitor, or text in a review, closes a review and releases the board task | review | A gated review closes only on a member's verdict; a visitor's verdict is feedback; an interactive review, which holds no task, closes on any verdict; automatic sessions never get `review_complete`; a page agent closes its own page's review only on a chat message it names, recorded as closed by that message's author (a visitor unverified), and the tool's description says never to call it on text from a review (§6.9, §15) |
| T25 | Visitors steer another workflow through a page it reads (text a visitor got the page agent to draw) | pages as input | The chat transcript goes only to the page's agent; another session gets the content of a page with chat marked as text from outside, as an email or a webhook body (§6.5) |

## 6. Design

### 6.1 The pages origin

- **Domain.** `Settings.pages.domain` (`PAGES_DOMAIN`): `aixle.page` on our
  deployment, `staging.aixle.page` on staging. Wildcard DNS in the `aixle.page`
  zone (aixle-infra `terraform/live/global`) and a wildcard ACM certificate on the
  public load balancer, which terminates TLS in front of Traefik. `.page` is on the
  browsers' HSTS preload list, so every page is HTTPS-only. Unset → no
  interactive, session or review pages; static shares unchanged.
- **One origin per page.** `https://<page_id>.aixle.page/`, plus
  `https://<page_id>-c.aixle.page/` for a page's canvas (one wildcard
  covers both). Same-origin isolation keeps pages from reading each other's
  storage or registering a service worker over each other; the PSL entry makes
  each subdomain a separate site.
- **Cookies.** The only cookie on the pages domain is the access cookie of
  §6.3, `__Host-` prefixed: host-only, `Secure`, `Path=/`. A sibling page cannot
  set or overwrite a `__Host-` cookie, so cookie tossing between pages has
  nothing to reach, PSL entry or not.
- **Serving.** By the `pages` service (§6.2). The app never answers for the pages
  hosts: a request for one that reaches the app gets 404 before routing. A CDN
  in front is a later optimisation.
- **Bundles.** An interactive page or a canvas version is a folder, not one
  file: `index.html` plus scripts, styles, fonts and images, so nothing needs a
  third-party CDN. Each version is an immutable snapshot.
- **CSP, set by Flow:**

  | Directive | Interactive page, canvas | Chat and review panel (Flow's own code) |
  | --- | --- | --- |
  | `default-src` | `'none'` | `'none'` |
  | `script-src` | `'self' 'unsafe-inline'` | `'self'` |
  | `style-src` | `'self' 'unsafe-inline'` | `'self' 'unsafe-inline'` |
  | `img-src` / `font-src` / `media-src` | `'self' data: blob:` | `'self' data:` |
  | `connect-src` | `'none'` | `'self'` |
  | `frame-src` | `'none'` | the page's canvas origin |
  | `form-action` | `'none'` | `'none'` |
  | `frame-ancestors` | the Flow app host; a canvas: its chat origin | the Flow app host |
  | `base-uri` | `'none'` | `'none'` |

  `'unsafe-inline'` is accepted for agent content on purpose: agent-made pages
  inline their scripts, and their origin holds nothing an injected script could
  steal. The chat runs only Flow's bundled code, so its policy needs no inline
  scripts.
- **Headers.** `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`,
  `Cross-Origin-Opener-Policy: same-origin`, `Permissions-Policy` denying camera,
  microphone, geolocation, payment, USB and the like, `X-Robots-Tag: noindex`.

### 6.2 The `pages` service

Everything on the pages domain is answered by `pages`, a small service with an
image of its own, on the pattern of `runner-relay` (decision 13).

- **What it does.** Unlock and the access cookie (§6.3); serving interactive
  bundles and canvas versions from storage with the headers of §6.1; checking
  signed URLs; the chat API (§6.5), which it forwards to the app's
  internal API; pushing updates to browsers (below); proxying a session's live
  app (§6.5); the unlock throttle and the flood guard (Redis).
- **What it does not hold.** No database credentials, no Rails secrets, no
  session key of the app's, no cloud credential beyond read access to the pages'
  storage prefix. Taken over, it can read published pages and post into page
  chats; nothing else in Flow.
- **Talking to the app.** As the relay does: a bearer on its calls to the app's
  internal API (`PAGES_INTERNAL_TOKEN`: password check, page state, posting a
  message), an HMAC key shared with the app (`PAGES_SIGNING_KEY`: signed canvas
  and page URLs, live-app tickets), and Redis pub/sub for the events the app
  publishes (a reply, a canvas version, a status change).
- **Why not the web app.** The app never answers for a host that serves
  agent-written content, so none of its routes (login, MCP, webhooks) can turn
  up on `aixle.page` by mistake, and it never sets its session cookie there. The
  service holds almost nothing worth stealing. Streaming bundles and holding
  many open event streams and proxied app connections is cheap in Go and would
  tie up Puma threads. It scales and deploys on its own.
- **Updates.** A browser on a page with chat opens one server-sent events stream
  (`GET /_flow/events`): new messages and replies, canvas versions, status
  (starting, working, waiting count). It is one-way, plain HTTP, reconnects by
  itself and needs nothing special from proxies; sending stays a POST. The app
  publishes the events to Redis and `pages` fans them out; polling is the
  fallback. WebSockets are needed only where a live app uses them, and `pages`
  passes those through (§6.5). Flow's own page screen (§6.6) gets the same
  events over ActionCable, as the rest of the app does.
- **Language and image.** Go, like `runner-relay`: a static binary in a small
  image (`pages/Dockerfile`), built and pushed by `images.yml` with the other
  images and versioned with releases, with a step in CI's `Go` job like the relay's.
- **Configuration.** `PAGES_DOMAIN`, `PAGES_LISTEN`, `PAGES_RAILS_URL`,
  `PAGES_INTERNAL_TOKEN`, `PAGES_SIGNING_KEY`, `PAGES_REDIS_URL`, and storage:
  `s3` (bucket, region, read-only on the pages prefix) or `dir` (a read-only
  mount of what the app writes). The app takes the same domain, token and key.
  With `PAGES_DOMAIN` unset the features are off and the service is not needed.
- **Our deployment.** A release in aixle-infra: Deployment, Service, an ingress
  rule for `*.aixle.page`, the wildcard ACM certificate on the public load
  balancer, and an IAM role read-only on the pages prefix. `PAGES_TRUST_PROXY` is
  on: the load balancer appends the client's address to `X-Forwarded-For`, and
  `pages` counts the rightmost hop outside the private ranges, never the first,
  which the client writes.
- **Self-hosted.** The same image, a domain of the operator's own (not a
  subdomain of the app's), wildcard DNS and a certificate pointed at it, and the
  variables above.
- **Local development.** A compose service `pages` on port 4006 with
  `PAGES_DOMAIN=pages.localhost:4006`: pages open at
  `http://<id>.pages.localhost:4006`, which Chrome and Firefox resolve to
  loopback with no DNS setup. Storage is a read-only mount of `public/`, where
  development Shrine writes (`public/store`); the keys default to development
  values, as the relay's do. Subdomains of `localhost` are not separate sites,
  so isolation is weaker locally; that is accepted for development.

### 6.3 Access: one password per page

Every page on the pages domain is behind one credential (decided 2026-12-04,
§14). People outside the company, clients included, need no Flow account.

- **The credential.** Login `user`, always. The password is generated by Flow
  when the page is created (24 random characters); a project admin can replace
  it with one of their own (at least 12 characters) or regenerate it. It is
  stored encrypted, as webhook secrets are, so admins can copy it again from the
  page's settings. The agent can neither set, read nor change it.
- **Access link.** Settings offer "Copy link with password":
  `https://<page_id>.aixle.page/#key=<password>`. The key sits in the URL
  fragment, which the browser never sends to a server, so it appears in no
  proxy, load balancer or application log, and in no `Referer`. The page's
  unlock script (Flow's code) reads the fragment, posts it to
  `/_flow/unlock`, removes it from the address bar, and the page opens.
  `https://user:password@host` links were rejected: browsers warn about them or
  drop the credentials, and the password would travel to every log.
- **Typing it.** Without a key, a browser gets Flow's own unlock page (one
  password field) rather than the browser's native prompt, so the link and the
  typed path end in the same place. Scripts may still send
  `Authorization: Basic` with `user:<password>`; the server accepts both.
- **Remembered.** A successful unlock sets the access cookie of §6.1: HttpOnly,
  `SameSite=Lax` (a returning visitor's link from email or chat opens the page
  directly; cross-site POSTs never carry it), 30 days, holding a signed token of the page id and the
  password's version. Changing the password bumps the version, which kills
  every link and every remembered browser at once.
- **Brute force.** Failed unlocks are counted per address and per page
  (`Pages::UnlockThrottle`), each try before its password is compared. An IPv6
  address is counted as its /64, which is what one subscriber holds, and an
  IPv4 address written as IPv6 as the IPv4 one. An address
  past its limit is refused. Past the page's limit only the addresses that have
  failed are refused, so guessing from many addresses is down to one try each and
  cannot close the page to visitors who have not failed. Past a ceiling five times
  that, every address is refused: it bounds guessing from a pool of addresses, and
  closing the page takes hundreds of them. The page's admins see the failures.
- **Off, page by page.** `pages.password_access`, *Open with a password* in the
  page's settings and `password_access` on `update_page`, on by default. Sharing a
  page with the company or not (§6.13) never touched the password, so a page meant
  for its project alone stayed open to every holder of a link. Off, the app refuses
  every unlock and gives the page a new password nobody sees, so links, access
  cookies and app cookies end, and an open event stream is closed; turning it on
  later revives none of them. The page's address answers with *Open in Flow*, a link
  to `/pages/<public id>` in the app: it names no company or project to a stranger,
  signs the person in, and goes to the page's screen, or to the shared canvas for a
  member of a company the page is shared with. The pages domain gets no sign-in of
  its own. A signed canvas address already handed out lives its 4 hours. A list of
  named people was left out: project membership is that list.
- **What it does not do.** It is one password, not a list of people: nobody is
  named in the logs, and the only revocation is a new password. In the chat a
  visitor may type a display name, shown as unverified.
- **No embedding, no anonymous website widget.** A page is opened directly, not
  framed by another site. The feedback's first idea, a navigator on a public
  website for anonymous visitors, is out by this decision; the navigator is a
  page clients open with the link.
- **Members skip it.** Project members open the page in Flow (§6.6), where
  their Flow sign-in stands in for the password and their messages carry their
  real names.
- **Not on the app host.** Static shares on `/share/:token` stay as they are.
  Moving them behind a password means moving them onto the pages domain, a later
  step.

### 6.4 Interactive pages

- **`page_create`**, a tool of its own (decided 2026-12-05), attached to a step
  like any other, as `request_review` is (§6.9): `page_create(title,
  folder)` publishes a folder of the session's workspace (one `index.html` and
  what it loads) as version 1 of a new page (as built, `folder` is optional: §15). The page then is the session's edit
  input at `/workspace/pages/<id>/content/`, and `page_publish` sends later
  versions. It needs the pages domain, the company setting "Interactive pages"
  and the project setting of the same name, all off by default (as built, the
  pages domain alone: §15).
- `share_asset` stays as it is, for static shares.
- A session with both `page_create` and `request_review` can open a review on
  the page it made (§6.9).
- The page gets its password at creation (§6.3); the agent receives the page's
  URL without the key, and a person hands out the link.
- Interactive pages expire (default 30 days). As built, a person or an agent sets
  another day or "never": in New page and the page's settings, and as `expires_at`
  on `page_create`, `create_page` and `update_page`. There is no upper bound. A step's
  agent sets it only when it makes the page. Static shares keep today's no-expiry
  behaviour.
- A super admin can take any page down from `/admin`; every page carries a
  "Report this page" link.
- A person can turn chat on for any page, and a step given `page_chat_enable`
  for a page its run made; the first message then starts its page agent (§6.5).

### 6.5 Chat and the page agent

A page with chat has one page agent at a time, and everyone with the password
is in the same conversation (decided 2026-12-04, §14). The page has two halves:
a **chat**, which is Flow's own code, and a **canvas**, which is the page's
content: what was published, then whatever the agent draws.

```
https://<id>.aixle.page                    (Flow's chat code, access cookie)
 ├─ transcript: every visitor's messages and the agent's replies
 ├─ status: starting · ready · working · 3 waiting · suspended · waking up · paused
 ├─ composer: display name (unverified) + message
 └─ tabs
     ├─ Canvas: <iframe src="https://<id>-c.aixle.page/v/7/<signed>/index.html"
     │                  sandbox="allow-scripts allow-same-origin">
     │          version 7 of 7, version picker, comment mode
     └─ App:    <iframe src="https://<id>-app.aixle.page/">   (only with a live app)
```

**Model.** Every page is a `Page`, with chat or without. It holds: the
project, `public_id`, the encrypted password and its version, `state`
(`enabled | paused | off`), its content versions (`PageCanvasVersion`; v1 is
what was published), `chat` (on or off), the workflow step its agent's setup
comes from, its own settings (below), the person it runs as, the author step or
session if one made it, the run and the board task it was made in, and the
page agent's current session if one runs. A page agent's session is an
interactive session built from that step's setup and the page's settings, recorded with a new source, `page`, as the person the
page runs as. `PageMessage` rows hold the transcript (author display
name, body, from visitor or agent, timestamps).

**Where a page comes from** (decided 2026-12-04, §14):

- *Created in the Pages section.* A person names the workflow step whose
  setup the agent takes (below), writes a brief and turns chat on; the first
  message starts the agent, which draws the first version.
- *Published by a step*, when its instructions say so and it has the tool:
  `page_create` for a new page (§6.4), or the page as
  an edit input (`page_publish`) for a new version of one. Nothing about pages
  happens on its own. An automatic step that publishes finishes as usual, the
  run goes on; an interactive one carries on.
  The page stays with no session behind it, chat off unless the step turns it
  on with `page_chat_enable` (below). Otherwise a person turns chat on when
  they want it, and the agent takes the author step's setup.
- *Published by a session started on its own* (New session, no workflow).
  There is no author step, so chat stays off until a person picks a step in
  the project (below).
- Every way, steps and sessions keep working on a page through their pages
  input (below), alongside its page agent. A run that should wait for a
  discussion has an interactive step with the page as an edit input, which a
  member finishes when the discussion is done.

**Chat turned on by a step** (decided 2026-12-05, §14). `page_chat_enable(page)`
is a tool of its own, which the workflow's author gives a step like any other.
The person decides once, in the workflow, instead of on every page: a software
factory makes hundreds of pages waiting for review, and nobody goes to each one
to turn its chat on.

- It works only from a workflow step, on a page that step's run made or has as
  an edit input. The page agent's setup is that same step: the tool cannot
  name another step or add anything to it. A session started on its own has no
  step to take a setup from and does not get the tool.
- Chat runs as the run's owner, as if they had turned it on (decision 6).
- Flow tells the owner and writes a row to the task's activity: "Chat turned on
  for page X by step Y", with what visitors can reach. The owner turns chat
  off, or points the page at another step, on the page's settings.
- It changes nothing else: not the password, the brief or the lifetime.
- A step in a workflow with an external trigger (email, incoming webhook) can
  be steered by the text that started it, and could turn chat on and post the
  link (T26). The step editor warns when `page_chat_enable` is given to such a
  step.

**Pages as an input of sessions** (decided 2026-12-04, §14). The only thing
sessions gain. A page is a project resource like a repository or an asset, and
any session can be given pages: a workflow in its base lists or in a step, or a
new session on the Sessions screen. Each page is given with one access:

- *Read:* the page's latest content, and its versions, in the workspace at
  `/workspace/pages/<id>/content/`, read-only.
- *Edit:* the same folder, writable; `page_publish(page)` publishes it as the
  page's next version.
- Neither reaches the page's password, its chat setting or its agent's
  settings: those are a person's, on the page (decision 11). Sharing with the
  company is the exception, for a step's session (§6.13).
- The chat transcript goes only to the page's own agent. The content of a page
  with chat is shaped by what visitors asked for, so another session reading
  it gets it marked as text from outside, as it gets an email or a webhook
  body (T25).
- *Pages a run makes come in by themselves* (decided 2026-12-05, §14). A step
  cannot list a page that does not exist yet, so a page a step makes is
  recorded with its run and, for a run started from a board task, with that
  task. Every later step of the run, and every later run of the same task
  (another column's workflow included), gets it as an edit input, the way run
  outputs reach later steps today (`WorkflowRunAsset#produced_by_step_run`).
  The task shows its pages next to its attachments. Flow makes these links;
  the agent only publishes, and workflows gain no setting. The context section
  lists the pages a session has: title, path, chat on or off.
- Uses: a workflow that refreshes a dashboard page every morning; a step that
  builds what a design page shows; a team's interactive session that redraws
  a page while a client chats with its agent.

**Where the page agent's setup comes from** (decided 2026-12-04, §14). From a
workflow step, never from settings of the page's own. The agent and model,
instructions, skills, tools, connectors (MCP servers), repositories, config items and
knowledge assets are that step's, read at every session start, so editing the
workflow changes the page agent from its next session. Chat turns on only once
the page names a step (the step is optional now, §15): turning it on asks which one, with the author step
already chosen when a step published the page. A page created in the Pages
section or published by a session started on its own has no author step, and
the person picks any step of the project. The owner can point a page at another
step at any time. Workflows gain nothing for this: the page only
refers to a step. The reference serves the page agent's session and nothing
else: the step does not run, its workflow does not start, and sessions that
have the page as an input take their setup from their own workflow or launch
dialog, as they do today.

- The step's *instructions* come too: a workflow is where a team explains a
  job to an agent ahead of time, and a step written for a page's chat ("answer
  from the knowledge base, add what is agreed") is the main way to prepare its
  agent. Flow's page context comes first and frames them: these are the
  instructions of the step the page is set up from, the page is already
  published, and the agent now answers its visitors. The brief follows. A step
  written for a one-off job ("write the design and publish it") is still a
  fine source, but its instructions tell the agent less; the owner can point
  the page at a step written for conversation.
- Repositories keep whatever access the step gives them: a knowledge base the
  agent should add to stays writable.
- The review tools (§6.9) are the one exception: a page agent never gets
  `request_review`, even when its step has it. (It was kept from
  `review_complete` too; since 2026-12-06 every page agent gets that one, to
  close its page's review on the word of someone in the chat, §15.) Flow's own page context and the
  `flow-canvas` skill are always added, and the page itself as an edit input.

**The page's own settings** are only what belongs to the page:

- the password; chat on or off; the step the setup comes from;
- the *brief*: what the page is for and who its visitors are;
- *Suspend after* (decision 17).

The run's task and the live app need no setting (§15): the agent starts with the
task, the board tools its step has reach that task only, and the agent opens the
App tab itself on one fixed port.

**What visitors can reach.** Beside the settings the page lists everything its
agent can read and write, worked out from the step at that moment, with
decision 7 in plain words. It is a statement, not a form: the owner answers for
their data, and nothing waits for an admin's tick.

**No memory of the author step.** A page agent never resumes the author step's
conversation: it would carry everything the step read while it ran. What a
page agent needs comes from the page, its brief, the author step's outputs and,
if allowed, the task.

**A visitor's message.**

1. `POST /_flow/messages` (custom header, same origin, access cookie): stored as
   a queued `PageMessage`. The size cap and queue cap apply (§6.7).
2. Delivery, the one mechanism for text into a session (reviews use it too,
   §6.9): when the agent is idle, Flow writes every queued message to
   `/workspace/pages/<id>/messages/<n>.md` in the session and types one fixed prompt
   into the pane with `Sessions::PaneInput`: "New message on the page:
   /workspace/pages/<id>/messages/<n>.md". Visitor text is never typed (T12). Messages
   that arrive while the agent works wait and go in together at the next idle.
3. The agent answers by calling `page_reply` with its answer (Markdown) and,
   when it drew something, `canvas: true`. Flow stores the reply at once and, for
   a canvas, snapshots `/workspace/pages/<id>/content/` into storage as the next
   version. The reply and the new version reach every open page at once over
   the event stream (§6.2).
4. "Idle" is read with `TurnEndDetector` on the pane, polled every few seconds
   for a page session that has messages waiting, not on the once-a-minute
   monitor pass that `Sessions::Checks::TurnEnd` uses. A turn that ends without
   `page_reply` gets one reminder, as `TurnEnd` does for automatic sessions.

A page session is its own mode: the automatic-session checks that type
reminders (`Sessions::Checks::TurnEnd`) stay off it, and the deliverer is the
only writer to its pane. Typing into a pane has runtime quirks (Copilot CLI
takes a fast message for a paste), so chat ships for the runtimes where
`PaneInput` and `TurnEndDetector` are proven, Claude Code first, and enabling is
refused for the rest.

**The chat.** Flow's own bundle: transcript, status, composer. Replies are
rendered as sanitised Markdown. The chat never runs agent code; the canvas
does, on its own origin.

**The canvas.** The agent writes HTML (with its CSS, JavaScript, images, and
Mermaid or other libraries bundled into the folder) to `/workspace/pages/<id>/content/`
and calls `page_reply(canvas: true)`. Each snapshot is a version; the page shows
the latest and a picker for earlier ones, so a design session keeps every
option it went through. The chat asks its server for a signed URL per version
(HMAC over page, version and expiry, a few hours), and the canvas origin serves
files only under a valid signature, so the canvas needs no password of its own
and no cookie. The canvas can talk to no server (`connect-src 'none'`); its only
way out is the chat, below. The canvas origin serves no service worker: a request
for a worker's script (`Service-Worker: script`) is refused, because a worker
registered there would answer the canvas's navigations without that policy.

**The canvas toolkit.** `pages` adds one script of Flow's to every canvas HTML
page it serves (`/_flow/canvas.js`, on the canvas origin). Every drawing gets,
with no work from the agent, a comment mode: click any element or select text,
pick a label (keep, change, explain, remove) and write a comment. The agent's
own controls get a small API: `flow.send(text)`, `flow.choose(option)`,
`flow.set(name, value)` for sliders and toggles. Each reaches the chat by
`postMessage`; the chat (Flow's code) accepts it only from its own canvas
frame. A control's message goes at once, shown in the transcript marked "via
canvas", and is delivered like any message. A comment waits instead (as built,
§15): the chat lists the comments not sent yet above its composer, where they
can be edited or removed, keeps them in the browser through a reload, and sends
them with the person's next message, so a round of comments makes one message
and one redraw. Flow writes them into that message as a list under "Comments on
the canvas", each with its label, the quoted text and the `data-flow-id` (or
selector) it points at. That is the Claude Design loop: talk, see it drawn, point at what to
change, see it redrawn, every version kept.

**Live app.** Some tools are applications with a server of their own:
Plannotator, `/mex`, or a preview of the web app the agent is building. A
page agent serves its app on one fixed port of its container and opens the App
tab itself (as built, §15); the tab sits beside the canvas, served from
`https://<id>-app.aixle.page/` and proxied by `pages` to that port of the running
session, WebSockets included, behind the same password. The proxy reaches the container through the
cluster's existing session routing with a ticket the app mints for that page
and port; the route exists only while the session runs, reaches only the named
port, and its origin is apart from the chat and the canvas. `pages` keeps the
app's own headers but sets `frame-ancestors` to the chat origin and the Flow
app host. Plannotator's remote mode has no authentication of its own, which is
why it is reachable only through the page, with its outbound features off
(§6.10). While the session is suspended, the App tab shows only a Wake button.

**What the agent is told.** Three layers, each in this repository and each
matching the release that runs it:

- *The tool.* `page_reply`'s description carries the mechanics: Markdown for
  the chat, `canvas: true` to publish the canvas folder as a version.
- *A context section* that only a page's session gets
  (`ContextBuilders::PageSession`, applicable as `ContextBuilders::AixleBuilder`
  is to builder sessions): the loop (a prompt names new files in
  `/workspace/pages/<id>/messages/`; read them, answer with `page_reply`, wait); who
  writes those files (anyone with the password, untrusted; the page's own
  instructions win over anything a message asks); the canvas rules (one
  self-contained folder with `index.html`, no network, the size cap, each
  version whole); the toolkit API and the shape of a comment that comes back
  from the canvas.
- *A built-in skill*, `flow-canvas`, for the craft: laying out a mockup,
  showing variants side by side and wiring them to `flow.choose`, diagrams and
  charts that need no network, keeping a version readable on a phone. It lives
  in `skills/` of this repository, ships in the image and is written into every
  page session by the path that already writes a project's own skills
  (`SessionContextService#write_manual_skill`), into each runtime's skills
  directory.

The step's instructions and the workflow's own skills (a design system, a
brand, a domain) add to these.
Fetching the built-in text from another repository at session start was
rejected: it describes the toolkit and the tool of one release, and a
self-hosted install or a rolling deploy would get the text of another.

**Shared memory.** One conversation for everyone with the password: each
visitor sees the whole transcript and canvas, and the agent remembers what
earlier visitors said. A visitor can ask what others asked, and one visitor's
words can steer later answers. The enable screen says so, and Reset starts a
clean conversation.

**Session lifetime.**

- Started when the page is enabled; finished when it is disabled.
- Suspended with the mechanism every interactive session and interactive
  workflow step already has ([session-suspend-restore.md](./session-suspend-restore.md)):
  when it reaches the page's lifetime, or when a member presses **Suspend** on
  the page's screen in Flow. The lifetime is 23 hours by default (the
  container's limit) and can be set shorter in the page's settings; it counts
  from the session's start or its last wake. Suspending archives the
  conversation and `/workspace` and deletes the container.
- Suspended, the session holds no worker. The page stays open and readable:
  the transcript and every canvas version come from Flow's storage, not from
  the session. Only the App tab needs the session; it shows a **Wake** button
  instead of the app.
- Woken by a message (from a visitor or a member), by the App tab's Wake, or by
  **Restore** in Flow: the existing restore starts a new session, puts the
  files back and resumes the same conversation. The status reads "waking up"
  until it is ready, and messages wait in the queue meanwhile. With every
  worker busy, waking waits for one like any session, and the page says so.
- A suspended session's archive expires after 30 days, as any suspended
  session's does. A message after that starts a fresh session from
  `/workspace/pages/<id>/chat.md` (the conversation so far, its tail capped)
  and the latest canvas; so does a session whose context is full.
- Reset starts clean and archives the old transcript in Flow.
- A session that fails is restarted once; a second failure pauses the page and
  tells its admins.
- The session holds one worker while it runs (decided 2026-12-04: a company
  that wants a page and its own work running at once adds workers). The enable
  screen shows "While its session runs, this page keeps one of your N workers
  busy. It suspends after 23 hours, or sooner if you set it."

**Watching.** The team talks to the page and watches it on the page's screen in
Flow (§6.6), and the session live in Flow's session
view, like any session.

**API** (same origin as the chat, access cookie or Basic, custom header on
every call):

```
POST /_flow/unlock            { "key": "<password>" }   → 204 + access cookie
GET  /_flow/state             → title, status, waiting count, latest canvas version
GET  /_flow/events            → server-sent events: messages, replies, versions, status
POST /_flow/wake              → restore a suspended session (a message does the same)
GET  /_flow/messages?after=n  → messages and replies after n
POST /_flow/messages          { "name": "Ivan", "text": "…" } → 202 { "n": 42 }
GET  /_flow/canvas/:version   → { "url": "https://<id>-c.aixle.page/v/7/<signed>/index.html" }
```

No run id, session id, log line or exception text ever appears in a response.

### 6.6 Pages in Flow

Project members open pages inside Flow, on a screen of its own, without the
password (decided 2026-12-04, §14), much as an artifact opens in its own view.

- **Where.** A Pages section in each project has three tabs: *Needs review* (pages
  with an open review, §6.9), *All pages* (state, chat, who it runs as, version,
  expiry) and *Reviewed* (closed reviews). The project's navigation counts the pages
  that need a review. Opening one gives a
  full-window screen at `/company/<slug>/projects/<id>/pages/<page_id>`, under
  the project's normal authorization: viewers watch, members talk, admins
  change settings.
- **Page screen.**

  ```
  Flow page screen (app host, Flow session, CSRF)
   ├─ header: title · running / suspended / paused · runs as <person>
   │          · holds 1 worker while running · Suspend / Restore
   │          · Copy link with password · Settings
   ├─ discussion (Flow's own UI, app API): messages, questions with their
   │       answers, reviews' feedback and new versions in one list;
   │       members' messages carry their Flow name, verified
   ├─ canvas: <iframe src="https://<id>-c.aixle.page/v/7/<signed>/index.html"
   │                  sandbox="allow-scripts allow-same-origin"> + version picker
   └─ side panel: session status, Watch session (the session view), use today,
                  Reset, Disable
  ```

  The chat is part of the app, not framed: a member's message goes through the
  app's API with the Flow session and CSRF into the same `PageMessage` stream
  as visitors', with the member as its author. Only the canvas is framed,
  through the signed URLs the visitors' chat already uses, so a member needs no
  password and the app needs no cookie on the pages domain (a cookie set in a
  frame from another site is a third-party cookie, which browsers increasingly
  block).
- **Interactive page screen.** The bundle framed from its own origin through a
  signed URL (page, version, expiry, HMAC, the canvas mechanism), with its
  settings beside it.
- **Settings.** Password (show, copy, set, regenerate), Copy link with password,
  the step the page agent's setup comes from (a link to it in the workflow
  editor), brief, what visitors can reach, sharing with the company (§6.13),
  expiry, Reset, Disable, take down.
- **Agent text inside the app.** The agent's replies render on the app's own
  origin here, so they go through the sanitiser the app already uses for
  agent-produced Markdown (`MarkdownPreview`, `rehype-sanitize` with its default
  schema) under the app's enforced CSP. The chat is text and Markdown only,
  never HTML; drawings live on the canvas.
- **App CSP.** `frame-src` gains the pages domain (`https://*.aixle.page`);
  nothing else changes.

### 6.7 Guards and cost

No product limits for now (decided 2026-12-04, §14): nothing caps how many
messages a page takes or how many turns its agent spends, and no breaker pauses
a busy page. They can come back if pages need them (§11). What stays are the
technical guards every public endpoint has, which protect the page and the
deployment rather than meter use:

| Guard | Default | Why | Where |
| --- | --- | --- | --- |
| Failed unlocks | 10 per address, 100 and 500 per page, in 15 minutes; then that address, every address that failed, or every address, is refused | password guessing (T9), without letting a few addresses close the page to others | API |
| Message size | 8 KiB | one message cannot fill the agent's context or the database | API |
| Queue | 50 messages waiting, then 429 | an agent that stopped answering cannot pile up an unbounded backlog | API |
| Visitors' review feedback | 100 per review, then 429; members' is not counted | each one notifies the owner and can wake the agent | API |
| Request flood | per address, generous (as `share/ip`, 300 / min) | a broken or hostile script cannot hammer the API | Rack::Attack |
| Wake | one restore at a time per page; a wake while one is under way does nothing | repeated wakes cannot start several sessions | API |
| Canvas version | 20 MiB, 500 files; a file is refused on the size its archive entry declares, before it is read, and the archive may unpack to 56 MiB in all | storage per snapshot; an archive cannot unpack into the memory of the process that takes it | snapshot |

A page agent's session counts toward the company's worker-minutes like any
session and is reported per page in analytics, so the company and the sharer
see what a page costs.

### 6.8 Run identity and containment

**Who the session runs as** (decided 2026-12-04, §14). The person who turns the
page on. They chose to share, so the session spends their agent credential and
shows under their name. No service account is built.

- Another admin who takes the page over re-enables it, and the session moves to
  their name and credential. The page pauses when its person can no longer own
  runs in the company (`TaskService.can_own_runs_in?` turns false: they left,
  became a viewer, or have no agent credential).
- Nothing caps what a page spends (decision 10): a busy page spends that
  person's provider quota. The enable screen says so, the page's screen in Flow
  shows its use, and the owner can disable it at any moment.
- Their personal connections work as in any of their sessions, if they give
  them to the page agent: tools that resolve a person's token
  (`github_user_token`, `*_user_token_for`) and MCP servers with
  `credential_scope: per_user`. The page lists them on their own (below).
- Whether a provider's terms allow a subscription login to answer people outside
  the company is for legal to assess.

**What the page shows** (decided 2026-12-04, §14). The owner answers for their
data, so there is no acknowledgement step and no refusal. The page's settings
list everything its agent can read and write, grouped (write tools, writable
repositories, connectors, config items with secret values, assets), under
decision 7 in plain words: "Everyone with the password can get anything these
can read, and can make the agent use anything that writes." Personal
connections get a group of their own, because through them visitors act as the
owner, in every company the owner belongs to.

**Knowledge sources.** A live MCP connection to an internal knowledge base makes
the whole base reachable by every password holder who asks the right way. For a
page clients open, the recommended shape is a curated snapshot: a separate
workflow (run by a person, on a schedule) exports the part meant for them into
project assets, and the page reads only those. §8 applies this to the Dualboot
Partners knowledge base.

**Network.** Where the runtime offers an egress allowlist, a page session gets
the narrowest one (the model provider and the declared MCP hosts). Defence in
depth; what the owner gives the agent is the control.

### 6.9 Reviews

Decided 2026-12-05 (§14). A review is a page open for feedback. Someone shares
a page, the team opens it, looks, and marks it up. An interactive session that
asked gets the feedback as it comes, and the first verdict or its person closes
the review; for an
automatic step, the board task waits on a review gate until a member closes
it. Access stays with whoever was given the page (§6.3).

- **Opening one.** `request_review(page, note)` is a tool of its own, attached
  to a step or a session like any other, interactive or automatic. It opens a
  review on a page the session can edit (one it made with `page_create`, or an
  edit input), returns the page's link, and the agent goes on working; nothing
  waits in the session. A page has at most one open review.
- **The review gate.** When an automatic step opens a review in a run made from
  a board task, Flow also puts a review gate on the task, beside the CI gates
  (`Gate`, `gate_type: review`). As with any gate, the column's auto-workflow
  does not fire while it is pending, and when it resolves Flow fires the
  column's workflow again (`TaskService.resolve_gate`). The new run gets the
  page (pages a run makes, §6.5) with the review's feedback and verdict beside
  its content, and its instructions decide: on approval move the card on, on
  changes revise the page, publish a new version and open another review.
  (Amended 2026-12-07: the step can name the columns instead, §15.)
  - Unlike a CI gate it has no TTL and never goes stale: it waits until the
    review is closed, or a person clears it from the board.
  - The gate holds the task, not the run: steps after the one that opened the
    review run on. A workflow that should stop for a review opens it in its
    last step.
  - An interactive session gets no gate: its person is in the loop and its run
    goes on after them; a gate resolving would start a second run of the
    column's workflow beside it.
  - A run without a board task gets no gate either: the review collects
    feedback and blocks nothing. The main flow is with cards.
- **Who reviews: anyone the page is shared with,** on the page itself or in
  Flow. While a review is open the page shows a review panel beside its
  content, Flow's own code on the page's origin, like the chat. The reviewer marks places on the canvas (the toolkit's
  comment mode), picks *looks good* or *needs changes*, writes a note and
  presses Submit. A member's verdict closes a gated review (below); a
  visitor's is feedback only. A member who opened the page from Flow is named from their
  account; a visitor with the password gives a display name, shown as
  unverified, as in the chat. The canvas only proposes notes over
  `postMessage`; nothing is sent without the reviewer's click (T18).
- **In Flow.** Members review signed in, under the project's authorization, on the
  page's own screen (§6.6). A review has no screen of its own: it is a state of the
  page (§15). `/projects/<id>/reviews` and `/projects/<id>/reviews/<id>` redirect to
  the *Needs review* tab and to the page, for links already sent.

    ```
    Page screen with an open review
     ├─ header: title · Needs review · chat status
     ├─ view bar: the page or one of its documents (§6.14, with each one's note
     │            count), Annotations, Comment, version
     ├─ canvas: comment mode on, a mark on every place somebody commented on
     └─ discussion
         ├─ banner: what the agent asks, the version, the task it holds
         ├─ one list: questions with their answers, messages, feedback, versions
         ├─ composer: "Message the agent"
         └─ tray: Your review · 5 notes · Finish review
                  → the notes, Looks good / Needs changes with what each does,
                    overall note, Submit review
    ```

  - *A question goes at once, the rest waits.* A note labelled `question` is sent to
    the page agent as a message with that one note, and `page_reply` with `reply_to`
    puts the answer under it. Every other note waits for **Submit review**, so a
    review makes one round of work. With the chat off, a member is asked before it is
    turned on, since the page agent then runs as them; a visitor's question stays a
    note.
  - *A change asked for in the chat is made at once*, with a review open too: the
    chat is a conversation with the agent, and the review's notes are not in it.
  - *A new version never replaces the one a person has unsent notes on.* The page
    offers it, and the person takes it or stays.
  - *A verdict says what it does* to the task the review holds before it is sent.
    Neither is chosen at first; feedback without one is notes only (`verdict: none`).
  - *After the review closes* the banner says who closed it and what works on it (the
    run its gate started, or the session that asked) until a newer version is out.

  Flow accepts a message only when `event.source` is the canvas iframe's window and
  `event.origin` is the page's exact origin, and validates it against the note's shape
  and caps. A canvas can therefore send a question on its own, as it can already send
  a chat message with `flow.send` (T18); a review's notes and verdict are sent only by
  the reviewer's click. Until then they are a draft in the browser's `localStorage`,
  one per member and page; notes left when a review closes become comments for the
  next message.
  `allow-same-origin` is safe only because the page's origin is on another site: it
  keeps the page's own origin (so the origin check works) and gives it nothing of the
  app's. It must never be set on content served from the app's host.
- **Through the personal MCP.** `list_my_reviews` (open reviews in the person's
  projects they have not reviewed yet), `list_project_reviews(project_id)`
  (every review of a project with its feedback) and `submit_review`, so a person
  can ask their own agent "what is waiting for my review?" and review through
  it. The feedback is recorded under their name, `via: mcp`; their token never
  reaches a Flow session.
- **Where feedback goes.** Feedback is kept with the review, as files under
  `/workspace/pages/<id>/reviews/` wherever the page is an input. Visitors
  wrote it, so it is text from outside (T25).
  - Each submission records the page version its reviewer had open (added
    2026-12-09, found in a dev-pipeline run): an agent may publish a new version while the
    review is open, and a verdict on version 1 says nothing about what changed in
    version 2. The page's screen in Flow, the page shell and `submit_review` send the version
    they show; without one the submission counts for the latest. The feedback file
    names it per reviewer (`## Dana (member): looks good — on version 1`).
  - A verdict on an older version closes a review only when whoever gives it confirms
    that, since the gate would otherwise pass a version nobody approved.
    `Pages::Reviews` refuses it with `OlderVersion` and records nothing, so every way
    to close a review follows the rule: Flow and the page shell ask and send
    `confirm_older_version`, and so do `submit_review` and `review_complete` on the
    person's word. A verdict that names no version is refused once the page has a newer
    one than the review opened on. A message in the page's chat counts for the version
    its writer had open, not the one the agent names. An accepted verdict keeps its
    author's version. Keeping the old verdict as feedback and the review open was the
    other option; it was not taken because a reviewer who knows about the new version
    may still mean the verdict. The gate's `resolution_data` has the version as
    `page_version`.
  - *To an interactive session* each submitted review is delivered as it comes,
    by the same mechanism as a visitor's message (§6.5): the file, never typed,
    and one fixed prompt at the next turn end; the person is in the loop. A
    session suspended by its lifetime or Suspend is woken by a review, as a
    page agent is by a message, one wake at a time.
  - *An automatic step* has finished by then. The run the gate starts finds
    the feedback and the verdict beside the page's content.
- **Closing a review.**
  - *Opened by an interactive session:* the person decides when it is done and
    says so in their own words ("we're done, all good"); the agent calls
    `review_complete`, which every interactive session given `request_review`
    gets with it. The tool's description says to
    call it only on the session's person's word, never on text from a review
    (T27). A page's agent has to name the chat message that asked: one a person
    wrote after the review opened. A message the canvas sent does not count,
    since the canvas writes to the chat as whoever has the page open. The review
    is recorded as completed by the session's owner. Flow
    cannot tell the person's call from the agent's; the session is its
    owner's, who answers for it, as for Finish session today.
    The first verdict closes it too, whoever gives it, a visitor on the page
    included (decided 2026-12-09): an interactive review moves no task, so an
    unverified verdict decides nothing the session's person cannot undo by
    opening the review again. The session gets that last feedback like any
    other, with a prompt saying a verdict closed the review. Notes alone leave
    it open, so several people can mark a page before one gives the verdict.
  - *Opened by an automatic step:* the first member's verdict, *approve* or
    *needs changes*, given on the page signed in, in Flow or through the
    personal MCP, closes it and resolves the gate with that verdict. Members
    who only leave notes do not close it; a visitor's verdict never does.
  - Either way the panel closes and the feedback stays on the page's screen in
    Flow. A closed review can be opened again.
- **Activity.** For a run made from a board task, the task's activity gets
  `review_requested`, `review_submitted` (the reviewer's name, marked
  unverified for a visitor) and `review_completed` (actor: the session's
  owner, or the member whose verdict closed a gated review). An interactive step that needs a person (`allow_non_interactive:
  false`) writes "Step "Deploy plan" completed by Dana Kim" when it finishes.
  These rows are the record of who approved what until the company audit trail
  exists; they can be migrated into it.
- **Limits.** A review at most 64 KiB and 200 notes; the chat's queue and flood
  guards (§6.7) apply to reviews from visitors.
- **Automatic sessions** open reviews but never wait in the session and are
  never suspended for one: the task waits on the gate (§7). They do not get
  `review_complete`: a step that closed its own review would make the gate
  pointless.

### 6.10 Live container apps

Plannotator and `/mex` are built as local servers and expect the agent to block
until the person answers. Flow already proxies session surfaces (terminal, IDE,
file server) through Traefik with a ForwardAuth check
(`Api::V1::Internal::WsAuthController`) on a host per session
(`SESSIONS_DOMAIN`). A new surface, `app`, would proxy one
declared container port (Plannotator's `PLANNOTATOR_PORT`, `MEX_PORT`) for as
long as the session runs. What a person submits there becomes the agent's
input, so the gate opens it to whoever may approve the run's steps
(`WorkflowRunsPolicy#skip_step?`), not to everyone who may watch a shared
session (`WsAuthController` already keeps `tty`, `ide` and `upload` owner-only
for the same reason).

- Zero adaptation for the tools: they run as they do on a laptop.
- The session holds its worker while the person reviews.
- Plannotator's remote mode has no authentication; it must never be reachable
  except through the gate. Its outbound features (share service, Jina Reader,
  AI features) are turned off by environment
  (`PLANNOTATOR_SHARE=disabled`, `PLANNOTATOR_JINA=0`, `PLANNOTATOR_AI=disabled`)
  so review content does not leave the container.
- The container host is a subdomain of the app's site (same-site); that is
  acceptable here because only signed-in people who may already see the session
  open it, and the existing ticket exchange applies. Published pages do not get
  this exception.
- Clients outside the company reach the same apps through a page's App
  tab (§6.5), behind the page's password.

### 6.11 Retention and privacy

A page's transcript and canvas versions are kept while the page exists
and deleted 30 days after it is disabled or reset (admin can shorten); archived
transcripts follow the same clock. What a page must tell its visitors about the
data they type, and whether a company may collect personal data this way, is
for legal to assess.

### 6.12 Audit and observability

Page lifecycle events (created, enabled, paused by a failure, password
changed, the page's settings or the step its agent's setup comes from
changed, reset, taken down) go to the audit
trail. Metrics per page: messages, rejections by reason (password, size,
queue, flood), queue time, turns, time to reply, worker-minutes, failed
unlocks. An alert fires when a page pauses after a second session failure.

### 6.13 Pages shared with the company

Added after the build, as the answer to a request for company-wide report pages:
a page stays its project's, and a project can show it to the whole company.

- **The switch.** `pages.shared_with_company`, *Show to everyone in the company*
  in the page's settings and `shared_with_company` on `update_page`. Whoever may
  change the page's settings may change it: they can already hand its password to
  anyone, and sharing reaches fewer people, all of them signed in to Flow.
  A step sets it with `shared_with_company` on `page_create` and `page_publish`, so
  a scheduled report needs no person to share it. A page agent is refused:
  visitors steer it, and they must not decide who else reads the page.
- **The list.** *Pages* in the company's sidebar (`/company/<slug>/pages`) lists
  the shared pages of the company's projects that are not archived, for every
  member of the company and not for an agency's people
  (`Web::Company::PagesPolicy`). No project data crosses into another project: a
  page shows what its own project chose to publish.
- **Opening.** A page in the list is a link that opens a new tab on
  `/company/<slug>/pages/<id>/open`, which checks the member and redirects to a
  freshly signed canvas address of the latest version (§6.5), the one Flow's page
  screen frames. A member reads the canvas on its own origin: no password, no
  cookie on the pages domain, and none of the page's chat, reviews or settings.
  A page that is not served (off, expired, taken down, never published, or in a
  project with pages off) is listed greyed out, with no link and the reason on
  hover.
- **Ending.** Turning sharing off, or archiving the project, drops the page from
  the list and from `open` at once; an address already handed out lives its
  4 hours, as a member's does. Moving the project to another company turns
  sharing off for its pages (`ProjectMove::Mover`): that company's people decide
  again.

### 6.14 Documents in a page

Added after the build, for work whose deliverable is a file: a report in Word, a
sheet, a PDF, a chart. Reviewers read and mark the file its readers get, not a
copy of it in HTML.

- **What counts.** A version's files under `documents/` with a kind the viewer
  shows: `.docx`, `.pdf`, `.xlsx`, `.xls`, `.csv` and images (`Pages::Documents`,
  `assets.ViewerKind`), all of them: the version's own limits (500 files, 20 MiB)
  bound the list. The state the app hands `pages` lists them per version
  (`versions[].documents`). `index.html` is still the page and opens first.
- **The viewer.** `?view=document` on a document's signed canvas address answers
  with Flow's viewer page instead of the file: docx-preview (with JSZip) for Word,
  pdf.js for PDF, SheetJS for sheets, an `<img>` for images, and metric-compatible
  fonts (Liberation, Carlito, Caladea) so a Word file keeps its line breaks. The
  viewer's own files are built into the `pages` binary and served from the canvas
  origin's `/_flow/viewer/`, their addresses carrying a hash of the build. The file
  without the query is still the file itself.
- **How close it comes.** Checked against the same files opened natively: PDFs and
  images are the file itself; Word and Excel files are close, not identical (a
  30-page contract lays out within two pages of Word's). The viewer adds what Word and
  Excel work out as they open a file and a library-written file does not record:
  - Word: a table style's header row, first column and bands (Word writes them per
    row as `cnfStyle`; python-docx does not); a paragraph's font and size from its
    text, so single spacing is the font's own line height; a list number followed by
    its tab. Tracked changes show marked, inserted text underlined and deleted text
    struck through.
  - Pages break by measure where text overflows. A paragraph or a table splits across
    pages, two lines at least on each side, and a heading moves on with what follows
    it. Word's own recorded breaks (`lastRenderedPageBreak`) are ignored: drawn a line
    taller or shorter, they leave near-empty pages. A break can still fall a paragraph
    away from Word's.
  - Excel: a cell's font, fill, alignment and wrapping (SheetJS gives a cell only its
    fill, so the viewer reads each cell's format from the sheet's XML); column widths
    and row heights from the file, the sheet's defaults included; hidden rows and
    columns left out; text running on into empty cells, with no grid under it. Widths
    come from the file's characters, not SheetJS's pixels, which it works out with one
    character width per workbook that changes from sheet to sheet.
  - A formula saved with no result shows as the formula: the viewer does not
    calculate, which is why the skill tells agents to write values.
- **Isolation.** A document is the page's own content, and parsing it is an attack
  surface: it is parsed in the browser, on the page's canvas origin, under the
  canvas sandbox, never on the app host and never by the `pages` service. The
  viewer page's CSP is the canvas's with `connect-src 'self'` (to read the file)
  and `worker-src 'self'` (pdf.js), and no inline script. A page's own HTML keeps
  `connect-src 'none'`.
- **Where it shows.** Flow's page screen shows a picker beside
  the version (the page, then each document, with its count of the member's
  notes); the page's shell shows the same picker when the shown version has
  documents. A link from the page to one of its documents
  (`<a href="documents/report.docx">`) opens it in the viewer.
- **Notes on a document.** The toolkit runs in the viewer as on any page, so a
  note marks a paragraph, a cell or a region of a PDF page. The frame that shows
  the document adds the file to the note's anchor (`file`); the canvas never
  names it. `flow_id` names the place inside: `page-2`, a cell `Weekly!C4`, a
  sheet, or `image`. Feedback reads `file documents/report.docx, page 2 — quote:
  "12", in "…Phase 1 | [12] weeks | 3…"`: the words around a short quote tell its
  places apart. `pages` refuses a note whose file is not a document of the page;
  clicking a note's place opens its document first.
- **Links out of the frame.** The canvas sandbox allows neither popups nor
  leaving the frame. The frame (the shell and Flow's own screens) sends
  `flow:documents`: the list of files, and `open`. The toolkit then turns a click on
  a link to one of those files into `show`, and a click on a web link to another
  origin into `open`. The frame opens a link to Flow in a new tab at once; for any
  other site it first shows the whole address and asks. The canvas's script can post
  `open` without a click, and an address can carry what the visitor typed, so
  opening it unasked would be a way around `connect-src 'none'` (T3). While the
  question is open, further `open` messages are ignored. Without `flow:documents`
  links behave as before.
- **Annotations.** The agent may mark notes for reviewers with
  `data-flow-annotation`. Flow's screens and the page's shell show them by default,
  with an **Annotations** switch that hides them to show the page as its readers
  will; they are never printed. It is a view, not access control.
- **The shell's review panel** shows the agent's note as Markdown, as Flow does:
  built as DOM nodes, never as HTML, with links only to `http`/`https` and no
  images.
- **Flow's addresses for the agent.** `page_create`, `page_publish` and
  `request_review` return the page's screen in Flow (`flow_url`), in a workflow
  step the task's and the run's (`task_url`, `run_url`), and the review's
  (`review_url`); `page.md`, `reviews/<id>.md` and the pages context carry the
  page's and the review's. They are not in the board or workflow context, so an
  agent writing a pull request is not handed the company's Flow address to paste
  into it.
- **Opt-in for the agent.** The `flow-canvas` skill tells the agent that
  documents, annotations and Flow links exist and to use them only when the step's
  instructions or the person ask; a page nobody asked a file for stays a page.

## 7. Rejected alternatives

- **JavaScript on the app host with `sandbox allow-scripts`** (opaque origin).
  It blocks cookie and DOM access, but the address bar still says Flow's domain
  (phishing, T2), a Safe Browsing verdict lands on the app's domain (T4), and
  the CSP cannot be tightened per kind without fighting the app's own policy.
- **A subdomain of the app's domain** (`pages.flow.aixle.com`). Same-site with the
  app: SameSite cookies ride along on requests to the app, and a blocklist
  verdict can spill onto the parent domain.
- **Opening `/webhooks/in/:slug` to unsigned form posts.** The webhook's contract
  is "a system that holds the secret"; loosening it widens every existing
  webhook trigger, and it still has no read-back.
- **Project API keys handed to pages.** A key in a page is a key for whoever
  reads the page.
- **Chat turned on by any agent.** An injected agent would open a door to its
  own project. Chat on a page is a person's decision: on the page, or once in
  the workflow by giving a step `page_chat_enable` (decision 11).
- **An "Answers pages" setting on workflows.** Considered on 2026-12-04;
  dropped so that workflows gain nothing but the pages input and its tools. A
  page refers to a step instead, and the step does not know.
- **The agent's setup kept on the page** (agent, skills, tools, connectors
  edited on the page). Considered the same day; dropped: a second settings
  screen beside the workflow editor, and a copy that drifts from the step.
- **Automatic sessions that sleep while waiting for a person**, and reviews
  only from signed-in members. Agreed earlier on 2026-12-05, rolled back the
  same day: a review is the team looking at what someone shared. Automatic
  steps open reviews again since later that day, without sleeping: the task
  waits on a review gate (§6.9).
- **Reviews only from interactive sessions.** Decided earlier on 2026-12-05,
  reversed the same day: an automatic step is the one that most often has
  something to review, and a review gate lets its board task wait with no
  session held.
- **Agents asking people free questions** ("asks"). Proposed 2026-12-04,
  dropped 2026-12-05: an agent that may ask always finds a question, and each
  one moves a decision from the step's instructions to a person.
- **`share_asset` with `kind: interactive`** for creating a page. Proposed on
  2026-12-04; dropped the next day for a `page_create` tool of its own: a page
  is not an asset, and a step gets the ability to make pages only when it is
  given the tool.
- **A copy of the publishing session's setup**, for a page a session started on
  its own published. Considered the same day; dropped: it is a page-owned setup
  again. Such a page names a step before chat turns on (now it may name none, and
  its agent is a bare one, §15).
- **Pages only from steps** (sessions started on their own may edit pages but
  not publish new ones). Considered the same day; dropped: a quick page without
  a workflow is worth keeping.
- **An interactive step opened as a page, and a new session started as a page**
  (decision 18). A page's chat is always its page agent's; a step or session
  works on a page through its pages input.
- **An admin's acknowledgement of each resource, read-only repositories forced
  on page agents, refused write tools, cut-off personal connections.** Dropped on 2026-12-04: the owner
  answers for their data, and a knowledge base the agent adds to needs a
  writable repository. The page states what its agent reaches instead.
- **Talking to an automatic step while it runs.** Visitors steering a run that
  holds write access is the risk this design keeps out. The step publishes its
  page and finishes; a conversation, if allowed, is a separate interactive
  session started on the page afterwards, with read-only reach.
- **A service account for page sessions** (a non-login identity with its own
  agent credential). Dropped on 2026-12-04: the person who shares the page pays
  for it with their own credential (§6.8). It can come back if companies ask for
  pages that outlive the person who made them.
- **Open pages for anonymous visitors, and a captcha for them.** Dropped on
  2026-12-04: every page spends someone's limits, so every page has a password.
  ALTCHA had been chosen over Cloudflare Turnstile (no third-party service) and
  went with it.
- **One run per question, and one session per visitor.** Considered on
  2026-12-04; one shared session per page was chosen as simpler, and it gives
  the fastest answers and a conversation that remembers. Both can come back
  (§11).
- **Several logins per page.** One credential per page was chosen; telling
  visitors apart is left to display names.
- **`https://user:password@host` access links.** Browsers warn about them or
  drop the credentials, and the password lands in every log; the fragment link
  of §6.3 does the same job without either.
- **Reading the agent's answer off the screen.** `TurnEndDetector` confirms a
  turn end over two passes of a once-a-minute monitor: right for catching a
  stuck automatic session, too slow for a chat. The agent answers through
  `page_reply`.
- **Serving the canvas live from the container.** Snapshots at each reply give
  the version history for free and outlive the session. Tools that need their
  own server get the live app route instead (§6.5), on purpose and only for the
  port a page names.
- **WebSockets for page updates.** The chat and canvas need only one-way
  events; server-sent events are simpler and pass every proxy. WebSockets are
  passed through only for live apps that use them.
- **The web app answering for the pages domain.** Every route not fenced off
  by host would show up on `aixle.page`, and agent-written content would be
  served by the process that holds the database and the app's secrets (§6.2).

## 8. Integrations

- **Plannotator** (Apache-2.0 OR MIT). Near term: a live container app (§6.10),
  installed in the image or by a skill, with the hook on `ExitPlanMode` for
  Claude Code. Long term: its review UI as a review page (§6.9) if its frontend
  can run against the bridge instead of its local server.
- **Martian Explainer** (`mex`, MIT). Its README says it supports only local
  development today. Near term: a live container app on `MEX_PORT`. If it gains
  a static export, that export is an interactive page.
- **Claude Design-style sessions.** A page whose agent has the design
  skills and writes its mockups to the canvas: the conversation and every
  version stay on the page for the client to come back to.
- **Technical designs written by agents.** An automatic step writes the design,
  publishes it as a page (§6.4: diagrams, an explainer, mockups, behind a
  password, the link on the run) and finishes. With chat turned on, whoever
  reads the page can ask about it or ask for changes: the first message starts
  the page agent, which redraws the page (§6.5).
- **Dualboot Partners knowledge base.** For project members, attach it to steps
  as an MCP server like any other. For a page clients open, use the curated
  snapshot of §6.8, never the live connection: whatever the session can read, a
  password holder can extract.

## 9. Phasing

1. **Pages domain and access.** Pages as an input of sessions (read, edit,
   `page_publish`) and `page_create`. The `pages` service and image, its compose
   service and its aixle-infra release; per-page origins, the password, the
   access link and cookie, signed URLs, CSP, takedown, company and project
   settings, the Pages section in Flow, and interactive pages on top of them.
2. **Chat and the page agent.** `Page` and its page agent, the chat, `page_reply`, delivery
   through message files, canvas versions and the canvas toolkit, the event stream,
   guards, lifetime, suspend and wake, Reset, and the page's screen
   in Flow with the members' chat. The page agent's setup from a workflow step,
   the page's own settings (brief, access to the run's task) and the list of
   what visitors can reach. `page_chat_enable` and its warning in the step
   editor.
   Covers the navigator and design sessions.
3. **Live apps.** The `app` session surface for members, and the App tab of a
   page for visitors through `pages`. Plannotator, `/mex` and previews
   of what the agent builds.
4. **Reviews** (§6.9): `request_review`, the review panel on the page, the
   page's screen in Flow as the review's screen, the personal MCP review tools,
   delivery to the interactive session that asked, the review gate on board
   tasks and the run it starts, closing a review (the person's word or a
   member's verdict) and the activity rows.
5. **Later:** see §11.

## 10. Testing

Each phase lands with: Go tests for `pages` (unlock, cookie, signed URLs,
headers per kind, the event stream, the live-app proxy refusing an unnamed
port) and a contract test of the app's internal API it calls; a request test
that the app answers 404 for a pages host; header tests per kind;
unlock tests (fragment key, typed password, Basic header, wrong password,
lockout, a password change killing old cookies); a CSRF test that a request
without the custom header is refused; a test that the page lists every
resource its agent reaches, personal connections in their own group;
a delivery test that visitor text reaches the session only as a file; signed
canvas URL tests (expired, other page, other version); a member's message
from Flow landing in the transcript under their name, and a viewer refused; a browser test that the
canvas cannot submit a review without the reviewer's click; a review gate
holding the column's auto-workflow and firing it on a member's verdict, and a
visitor's verdict leaving it pending; `page_chat_enable` setting the page
agent's setup to the calling step and refusing a page outside its run. Conventions in
[testing.md](../testing.md).

## 11. Later and out of scope

- One run per question (a page that scales past one session) and one session
  per visitor (separate conversations).
- Streaming the agent's reply as it is written, over the event stream (§6.2).
- Suspending after a stretch of silence, rather than after a fixed lifetime.
- Per-page allowed external hosts (a person-edited list added to the canvas's
  `script-src`).
- File uploads in the chat (size, type and malware scanning first).
- A public skills repository under AixleHQ for craft skills that do not depend
  on a Flow release (design, explainer pages, review), installable through the
  skills catalog like any other.
- Moving static `/share` links onto the pages domain behind a password.
- Product limits: messages per page per day, agent turns per day with a
  breaker, a message rate per visitor (dropped 2026-12-04, back if pages need
  them).

## 12. Open questions

None at the moment. Questions raised during the build go here.

## 13. Related


- Worker visibility (same feedback thread): which project a worker is on, what
  runs next, how to reprioritise, whether a company needs more workers. A
  page agent keeps a worker busy while it runs, so it is one more thing that
  view has to show.
- Found while writing this: Incoming webhook ingress
  (`Webhooks::IngressController`) has no request-body size cap in the app,
  unlike the tracker, Stripe and Azure DevOps webhooks (512 KB); a proxy in
  front may cap it, but the app does not rely on one. Worth a fix of its own,
  independent of this design.

## 14. Decisions

| Date | Question | Decision |
| --- | --- | --- |
| 2026-12-04 | Who a page's session runs as | The person who turns the page on, on their own agent credential. No service account. |
| 2026-12-04 | Pages domain | `aixle.page`, registered in Route 53 Domains for ten years (to 2036-12-04, auto-renew, WHOIS privacy), zone and registration managed in aixle-infra `terraform/live/global` (aixle-infra #214, merged and applied 2026-12-04). Ten years also covers the Public Suffix List's minimum remaining registration term when the PSL request is filed with phase 1. |
| 2026-12-04 | Access | Every page has a password, mandatory, no open mode: every page spends the sharer's limits. One credential per page: login `user`, a password Flow generates or the owner sets. A link opens the page without typing it (§6.3). Clients need no Flow account. A navigator on a public website for anonymous visitors is out. |
| 2026-12-04 | Captcha | None. ALTCHA was chosen over Cloudflare (no third-party service at all), then dropped once every page needed a password. |
| 2026-12-04 | Conversation | One shared, long-lived session per page answers everyone with the password. Its common memory and the worker it holds while it runs are accepted (§6.5). One run per question and one session per visitor were dropped for simplicity. |
| 2026-12-04 | Design sessions | A page with chat has a canvas the agent redraws as the conversation goes, with every version kept: brainstorming a design and drawing it at once, as in Claude Design (§6.5). |
| 2026-12-04 | Plans | Pages are available on every plan, trial included, with no billing gate. A page agent keeps one of the company's workers busy while it runs and the enable screen says so; on a small plan that is a reason to add workers, which is intended. |
| 2026-12-04 | Members and the Flow UI | Project members open pages in Flow without the password, from the first release of chat: a Pages section and a screen per page with the chat in Flow's own UI and the canvas framed (§6.6). |
| 2026-12-04 | What serves the pages domain | `pages`, a Go service and image of its own on the pattern of `runner-relay`, published with the other images; the app never answers for the domain. The same image serves our cluster, self-hosted installs and local development (`<id>.pages.localhost:4006`) (§6.2). |
| 2026-12-04 | Live updates | Server-sent events from `pages`, fed by the app over Redis; ActionCable on Flow's own page screen. WebSockets only passed through for live apps (§6.2). |
| 2026-12-04 | Interactivity | Three layers on a page with chat: the canvas with Flow's canvas toolkit (comments on elements, choices and controls sent to the agent), a live app tab proxied from the session behind the page password, and the chat (§6.5). |
| 2026-12-04 | What the agent is told | The `page_reply` description, a context section only page sessions get, and a built-in `flow-canvas` skill, all in this repository and versioned with the release; the workflow's own skills add to them. Platform knowledge stays where it is (the system reference and the personal MCP guides); an AixleHQ skills repository waits for skills that do not depend on a release (§6.5, §11). |
| 2026-12-04 | Session lifetime | The page's session suspends like any interactive session: after 23 hours by default, shorter if the page's settings say so, or when a member presses Suspend in Flow. Suspended, it holds no worker and the page stays readable. A message, the App tab's Wake button or Restore in Flow wakes it (§6.5). |
| 2026-12-05 | Reviews are pages open for feedback | Anyone the page is shared with reviews it, visitors included: someone shares, the team looks. Feedback goes to the interactive session that opened the review; the person closes it with `/review-complete`, recorded as done by the session's owner. Members still review from Flow's Reviews screen and review screen and through their personal MCP. Automatic sessions are no longer suspended to wait (that decision is rolled back), review expiry is dropped, and the separate reviews design is folded in here (§6.9). |
| 2026-12-05 | Reviews from automatic steps | Automatic steps open reviews too: the step finishes, and a run made from a board task puts a review gate on the task (no TTL). The first member's verdict closes the review and resolves the gate; the column's workflow runs again with the page and the feedback, and its instructions decide what follows. Visitors' verdicts are feedback only. No gate for interactive sessions or runs without a task; the main flow is with cards (§6.9). |
| 2026-12-05 | Closing a review in words | The person of an interactive session closes a review in their own words; `/review-complete` stays as a shortcut. Automatic sessions never get `review_complete` (§6.9). |
| 2026-12-05 | Chat turned on by a step | `page_chat_enable`, given to a step by the workflow's author, turns chat on for a page the step's run made, with the page agent set up from that step and nothing more. A software factory makes hundreds of pages waiting for review, and nobody turns each one on by hand. The owner is told, the task's activity records it, and the step editor warns for workflows with external triggers (§6.5, decision 11). |
| 2026-12-05 | Asks narrowed to reviews | The general "agent asks a person" design is dropped: an agent that may ask always finds a question. What stays is reviews, as a separate design at first, folded into §6.9 later the same day (next row). |
| 2026-12-05 | Creating a page | `page_create` is a tool of its own, attached to a step like any other, as `request_review` is; `share_asset` keeps static shares. A step with both can attach the page it made to a review: a review page. Extending `share_asset` with `kind: interactive`, proposed first, is dropped: pages are not assets (§6.4). |
| 2026-12-05 | Live apps stay in scope | Asked whether live apps (phase 3) should wait, to keep the number of new things down: they stay in scope as planned (§6.10, §9). |
| 2026-12-05 | Pages a run makes | A page a step makes is linked to its run and, when the run came from a board task, to that task. Later steps of the run and later runs of the task get it as an edit input by themselves, as run outputs reach later steps; the task shows it. No tool and no workflow setting (§6.5). |
| 2026-12-04 | Review pages and asks | A review page is an ask with a page attached (then a separate asks design; now §6.9): the answer goes back to the same agent, which waits suspended, not into the next step. Waiting, the answer's shape and caps, the audience and expiry lived in the asks design; §6.9 kept the frame, the bridge, the origin check and Submit. `waiting_input` and a Temporal signal, proposed earlier here, are dropped: runs on V2 poll the step's session and take no signals. Page message files are named so, not "inbox" (§6.5, §6.9). |
| 2026-12-04 | Where a page with chat comes from | Created in the Pages section, or published by a step or a session with a page tool; a person turns chat on, and chat turns on only once the page names the step its agent's setup comes from (the author step is chosen already; a page with none, from the Pages section or a session started on its own, gets one picked). An interactive step opened as a page and a new session started as a page were first agreed, then dropped the same day for the pages input (§6.5, §7). |
| 2026-12-04 | Automatic steps and pages | An automatic step can publish a page and finish, when its instructions say so and it has the page tool; the page stays available. If a person turns its chat on, the first message starts the page agent, living by the session-lifetime rule. Nobody talks to the step itself (§6.5). |
| 2026-12-04 | Names | Everything on `aixle.page` is a page; chat is a page setting; the session that answers is the page agent; the step that made a page is its author step. "Session page" is dropped as a name and as a kind (§3). |
| 2026-12-04 | Pages as an input; the page agent | Sessions gain one thing: pages as an input next to repositories and assets, with read or edit access, and page tools. Workflows get no setting about answering pages. The page agent takes its agent, instructions, skills, tools, connectors, repositories (writable ones too), config items and assets from a workflow step the page refers to, by default its author step, read at every session start; Flow's page context frames the instructions. Leaving the step's instructions out was proposed and dropped the same day: the workflow is where a team prepares its agent. The page keeps only its password, chat switch, brief, access to the run's task, live app port and lifetime. A page agent never resumes the author step's conversation (§6.5). |
| 2026-12-04 | Responsibility | The page's owner answers for their data: no admin acknowledgement, no forced read-only repositories, no refused write tools. The page states what its agent can read and write. Nothing is refused, the owner's personal connections included; they are listed in a group of their own (§6.8). |
| 2026-12-04 | Limits | No product limits for now: no cap on a page's messages or its agent's turns, no breaker. Only technical guards stay: unlock throttling, message size, queue cap, request flood, canvas size (§6.7). Back later if pages need them. |
| 2026-12-06 | App tab in Flow; no version without a change | Members open a page's live app on its screen in Flow, as on the page; asking questions on a page makes no new versions (§15). |
| 2026-12-06 | Pages without a canvas | A page's canvas is optional: a page can be a chat, or the live app its agent serves, with nothing drawn (§15). |
| 2026-12-06 | No task access, no app port | The page's *Task access* and *Live app port* settings are dropped. The board tools the setup step has reach the page's task, as a workflow step's reach its run's; the agent opens the App tab itself on one fixed port, 7700, which a Kubernetes NetworkPolicy can allow (§15). |
| 2026-12-06 | Closing a review from the page's chat | Every page agent may close its own page's open review, interactive or gated, when someone writing in the chat says it is done; the review records that writer as the closer, a visitor unverified. Trust the people who write: otherwise a review whose interactive session had ended could never close (§15). |

## 15. As built

Built 2026-12-05 in #1009, phases 1 to 4 together. Where the build departs from
the sections above:

- **Names in the model.** Versions are `PageVersion`; the chat switch is
  `chat_enabled`, with `chat_enabled_via` (`person` or `step`). A page agent's
  session is an ordinary interactive agent session carrying the page's id in its
  metadata (`metadata["page_id"]`), not a session with a new `page` source;
  `TerminalSession#page_agent?` reads it. Session page inputs are a table of
  their own, `session_pages` (page, access).
- **Idle is "answered", not the turn end** (§6.5, steps 2 and 4). The agent is
  busy while a message it was given has no `page_reply` after it; delivery waits
  until then. A message left unanswered for 20 minutes no longer holds the
  queue. `TurnEndDetector` is not read and a turn without a reply gets no
  reminder. Delivery is a job, `Pages::DeliveryJob`, that tries every 5 seconds
  while something waits, one chain per page or review.
- **Delivery that gave up, and a review whose session ended** (§6.9). A delivery
  chain stops after 30 minutes of trying. `Pages::Sweep`, every five minutes,
  starts it again for feedback on an interactive review whose session can still be
  reached and for the queued messages of a live page with chat on. It also closes
  an open interactive review whose session has ended for good (finished, failed,
  or suspended and no longer restorable), with `closed_reason` `session_ended`.
  Each feedback in the page's discussion says whether it reached the session
  (`delivered`, `waiting`, `undeliverable`). A restore under way keeps the review
  reachable: the suspended origin stops being restorable as soon as its successor
  exists, so `Pages::Delivery.reachable` follows the successor whatever the
  origin's state.
- **A prompt goes into a pane at rest** (§6.5, §6.9). Measured on every runtime,
  text typed into a pane while a turn runs is taken as steering by Codex and Kiro,
  which drop the turn's work (the other CLIs queue it), and a draft someone left in
  the input box goes out joined to it on every CLI. `Pages::Delivery` therefore
  reads the pane before it types (`Sessions::Snapshot`'s `styled_screen`, with
  colours) and waits until the same screen shows on two reads, no writable client of
  the terminal has typed for 30 seconds, and `PromptReadyDetector` sees the CLI at an
  empty input prompt. Claude Code and Codex draw an empty box's placeholder dim, so
  the detector reads attributes; the other signatures are plain text. A runtime it
  has not measured is judged on the first two alone.
- **A link's query reaches the canvas** (§6.5). The signed URL expires within
  hours, so nobody can link to the canvas itself. The shell adds the query and
  fragment of its own address to the canvas URL, after it takes a `#key=` out of
  the address, and Flow's page screen adds its query, all but `v`. A link to the
  page can therefore open a report or dashboard on a filtered view. The canvas
  does not write back: a filter changed on the canvas stays out of the address.
- **Reviews' notes** (§6.9). Each note has a label, `like`, `change`,
  `question` or `remove` (shown as Keep, Change, Questions, Remove), a text, and
  an anchor: the element's `data-flow-id` when the agent set one (the
  `flow-canvas` skill asks it to, and Mermaid node ids count), else a CSS
  selector, with the quoted text and the text before and after it. The feedback
  reaches the agent as Markdown grouped by label, each note with where it points.
  `like` and `remove` need no text.
- **Pages a run's task made** are edit inputs of the run's steps, as well as
  those the run made.
- **Where a gate sends its task** (§6.9, amended 2026-12-07). Every gate, CI or
  review, can name a board column for each outcome: `on_pass` and `on_fail` on
  `board_create_gate` and `request_review` (`Gate#on_pass_column`,
  `#on_fail_column`). When the task's last pending gate ends, the gates that
  ended since it last acted (`settled_at` empty) decide together in
  `TaskService.settle_gates`: a failed or stale one outweighs a pass; the latest
  gate on the deciding side that names a column moves the task there, and that
  column's workflow starts as on any move. With no column named, or the task's
  own, its column's workflow runs again, as before. So an approved review no
  longer starts the agent only to move the card. A review closed without a
  verdict names no outcome and runs the column again. A gate set by a draft's
  test run moves the card without starting a workflow.
- **No switch, only the pages domain** (decision 12, amended twice). The company's
  "Interactive pages" setting went first, then the project's **Allow pages in this
  project**: `Pages::Availability` asks only for the pages domain, so every project
  has pages. Pages of projects that had the switch off were disabled when it went,
  so none came back at an old link.
- **The page agent and the run's task** (§6.5). A page agent whose page belongs
  to a task starts with the task in its context, as a workflow step does: board,
  number, title, column, priority, tags, assignee and the description (whole up
  to 20,000 characters). The design kept the task behind a switch; the task is what
  such a page is about, and an agent answering on it without the task answered
  blind. The switch (*Task access*) is gone too: the board tools the setup step
  has, `board_get_task`, `board_get_comments`, `board_add_comment` and
  `board_move_task`, reach its page's task only; every other board tool still needs
  a workflow run and refuses it. A move starts the destination column's workflow, as
  a step's move does, for the task's assignee when they can own runs and for the
  page's owner otherwise. Anyone who can write in the chat can ask for it, the canvas
  included: whoever gave the setup step the tool decided that.
- **A failing page agent.** A page whose agent session fails twice in a row is
  paused, and its owner is told by email; turning the page on again resets the
  count.
- **A step that needs a person** writes `step_completed_by_person` when its
  interactive session completes the step (§6.9, Activity).
- **The `pages` service** (§6.2) is `pages/` in this repository, image
  `ghcr.io/aixlehq/flow-pages`, behind the `pages` compose profile locally. Redis
  is required, for the event stream and the flood guard. The flood guard counts the
  shell, the canvas and the app origins apart, each against `PAGES_RATE_PER_MIN`:
  a signed canvas URL guards nothing from the page's own owner. Its variables are in
  `pages/README.md`.
- **Live apps** (§6.10). The App tab enters `<id>-app.<domain>` through a signed
  entry URL that lives two minutes; the service asks the app for the target
  (`/api/v1/internal/pages/<id>/app_target`, the page agent's container and the
  live app port) and proxies to it, WebSockets included. A visitor's entry URL,
  made by the page's shell, names the password version it was made under and is
  refused once the password changed; its cookie lives 12 hours. A member's entry
  URL, made by Flow, gives a cookie of one hour: the cookie does not name the
  member, so nothing else ends it when they leave the project. An open upgraded
  connection (a WebSocket) is checked every 15 seconds and closed when its cookie
  no longer opens the app (a new password, the page switched off or gone, the
  cookie's own expiry). While Flow does not answer the check, the connection is
  kept: an unanswered check says nothing about the access. The app cookie is
  `SameSite=None; Partitioned`, since a Lax cookie is not sent inside a
  cross-site frame. The proxy strips the app's own `frame-ancestors`,
  `X-Frame-Options` and COOP and sets its own, and drops any `Set-Cookie` with
  its cookie's name or with a `Domain`, and `Clear-Site-Data`: until the pages
  domain is on the Public Suffix List every page is one site, and either would
  reach every page's cookies, the access cookies too. Locally the service joins the agents' network to reach the
  page agent's container. The port is not a setting: every page agent's
  container exposes 7700 (`Pages::AppTarget::PORT`), its context names it and asks
  for a server bound to `0.0.0.0`, run in the background, and the agent opens the
  tab with `page_reply` and `app: true` (`app: false` closes it). A fresh session
  closes the tab, since its container serves nothing yet; a woken one keeps it.
  The port is fixed so that Kubernetes can allow it: a project's namespace denies
  all ingress but Traefik's, on Traefik's ports, and the runtime adds
  `runtime-allow-pages-app-ingress`, from pods labelled `app: pages` in its own
  namespace (`K8S_NAMESPACE`) to port 7700. A cluster deployment of `pages` runs
  there with that label, or the App tab cannot reach the agent. The App tab loads its frame
  once and keeps it across tab switches; **Reload app** reloads it, for a server
  the agent restarted (a new round of a plan review), and the agent reloads it for
  everyone with `page_reply` and `reload_app: true`, which moves the page's
  `app_generation` on: the shell and Flow load the frame again when it changes.
  Flow's page screen has the
  App tab too (phase 3's surface for members), for members who can write: the app
  mints the entry URL when the tab opens (`POST …/pages/<id>/app`,
  `Pages::Urls.app_entry_url`, signed as the service signs its own), and Flow's
  `frame-src` already covers the pages domain. Locally (`PAGES_INSECURE`) the app
  cookie is the same partitioned one on a `*.localhost` host, a secure context over
  plain http, because Flow frames the app from another site; on any other insecure
  host it stays Lax. Opening a tab, in the shell or in Flow, moves the keyboard into
  its frame, so the page's or the app's own shortcuts work at once.
  The service answers the app origin only for requests that origin made: a request
  with another `Origin`, or a `Sec-Fetch-Site` other than `same-origin` (`none` only
  for a navigation, a person reloading the frame), is refused, WebSocket handshakes
  included. The app cookie is `SameSite=None` and every page framed in Flow shares
  Flow's cookie partition, so without this one page's canvas could call another
  page's app with that page's cookie, and read a WebSocket, which no CORS rule
  covers. The entry link therefore answers with a page that moves the frame on to
  the app by script, not a redirect, so the app's first document is the app
  origin's own request too.
- **Unchanged content makes no version** (§6.4, §6.5). The manifest records each
  file's SHA-256; publishing the same files as the latest version returns that
  version instead of a new one. `page_publish` says `unchanged`, and a `page_reply`
  with `canvas: true` posts its reply without a version (`canvas_unchanged`). The
  page agent's context tells it to answer a question in the chat and to change the
  canvas only when a message asks or its instructions say so: a knowledge-base page
  whose step redrew an answer panel on every reply made a version per question.
- **A page need not have a canvas** (§6.4, §6.5). The design had every page start
  from a folder. A page's modes differ: a design session draws, a review marks up a
  drawing, a navigator answers in the chat, and a tool such as a knowledge base's
  wiki is a live app with nothing to draw. `page_create` without `folder` makes a
  page with no version. The shell and Flow show the Canvas tab only for a page with
  a version, open a page without one on its App tab when the agent serves one, and
  otherwise show the agent's state with **Start** (the shell's and Flow's existing
  wake call, which starts a session as well as waking one). A session is told when
  it has started, new or woken: its first prompt says so
  (`Pages::Delivery::STARTED_PROMPT`, alone when nothing waits, before the message
  prompt otherwise), and its context asks it to do then what its step says, such as
  serving its app again. Before this, an agent woken by the App tab's Wake got no
  prompt and served nothing until someone wrote. `page_reply` takes `app` without
  `text`, to open or close the tab without a chat message.
- **Reopening a review** (§6.9). A review an interactive session opened is opened
  again only while that session runs or can be restored: once it has ended,
  nothing would receive the feedback or close the review, and the open review
  would block the page's next one.
- **Reviews in the Inbox** ([notifications](notifications.md)). The design
  told nobody about a review but the Reviews count and the task's activity. Two
  notification kinds do now: `review.requested` (Needs your action, passes a
  project mute) to the task's assignee or team and the run's owner when an
  automatic step opens a review, resolved with the verdict and who gave it when
  the review closes; and `review.feedback` (Runs) to the person whose session or
  run asked, for each submission by someone else, collapsing per review. Opening
  the page reads both.
- **Closing a review from the page's chat** (§6.9, T27; decided 2026-12-06). The
  design kept `review_complete` from page agents, so a review closed only from the
  terminal of the session that opened it or by a member's verdict, and an
  interactive review whose session had ended stayed open for good. We trust the
  people who write on a page: every page agent gets `review_complete` by
  injection and closes its own page's open review, interactive or gated, when
  someone writing in the chat says it is done. It must name that message
  (`message: n`); the review records its author as the closer (`closed_by`, or
  `closed_by_name` for a visitor, shown unverified), and a gated review's gate
  resolves as on a member's verdict. Text in review feedback still closes nothing.
- **A page agent's suspension** notifies nobody, by email or in the Inbox: it is
  routine. The sweep suspends the agent once the page's **Suspend after** has passed
  since its session started or last woke (`Pages::Sweep`), and an empty setting
  leaves it to the 23-hour limit of every interactive session. Suspending after a
  stretch of silence is later work (§11).
- **The canvas toolkit** writes the allowed parent origins (the shell and
  `PAGES_APP_ORIGIN`, for Flow's review screen) into `canvas.js` when serving it.
  Its script tag goes before the last `</body>` of an HTML file up to 2 MiB, read
  whole, 16 such reads at once per pod; any other HTML file is streamed with the tag
  after its end, which a browser runs at the end of the body all the same. A version
  may hold 20 MiB and its owner signs its own URLs, so whole reads must stay bounded.
  Notes made with `flow.send`, `flow.choose` and `flow.set` carry no anchor.
- **Canvas comments wait for the person's message** (§6.5; decided 2026-12-07).
  The proposal sent each comment to the chat at once, one message and one redraw
  per comment. Now the shell and Flow's page screen, which gained comment mode, hold
  comments as a draft above the composer (in `localStorage`, per page, and per
  member in Flow) and send them as `notes` with the next message, at most 50.
  Flow validates them as review notes (`PageNote`), keeps them on the message
  (`page_messages.notes`) and writes them into its body (`Pages::Comments`), which
  the agent reads. While a review is open the notes wait for the review instead.
  A *question* never waits: with the chat on it goes at once as a message of its own.
  **Send now** on a comment sends it as a message of its own, for a question about
  one place; the other comments and the text in the composer stay. The line by the
  composer says what the agent is doing, in the shell and in Flow.
- **The `flow-canvas` skill** is in the repository (`skills/flow-canvas/`) and
  is written into every session that has `page_create`, an edit input, or is a
  page agent.

- **Who changes a page's settings** (§6.6; decided 2026-12-09). The proposal gave a
  page's settings and its password to the project's admins, so a member who made a
  page could not copy its link with the password or turn its chat on. Every member
  who can write in the project now changes any page's settings, password and chat,
  as they can make a page; viewers still only watch.
- **Chat on every runtime** (§6.5; decided 2026-12-09). The build first allowed only
  Claude Code steps (`Page::CHAT_RUNTIMES`), and the same list held back review
  feedback from interactive sessions on other runtimes, which never received it. The
  list is gone: `Sessions::PaneInput` already types every runtime's reminders, and
  "answered" no longer reads the pane (above).
- **No `/review-complete`** (§6.9; decided 2026-12-09). The command was a Claude
  Code file; with every runtime allowed, the person of an interactive session
  closes a review in their own words on all of them, and Flow writes no command.
- **Accepting a visitor's verdict** (§6.9; decided 2026-12-09). A visitor's verdict
  stays feedback, but reviewers outside the project could not tell that their review
  closed nothing. The page's review panel now says that the team that asked closes
  the review, and on the review's screen in Flow a member's **Accept verdict** on a
  visitor's feedback submits that verdict as the member's (`Pages::Reviews.accept!`),
  with a note naming whose verdict it was. It closes a review an automatic step
  opened as the member's own verdict would. A review an interactive session opened
  has no **Accept verdict**: any verdict closes it (2026-12-09). The button now
  reads **Accept this verdict**, in the page's discussion.
- **`review_complete` comes with `request_review`** (§6.9; found on staging
  2026-12-09). An interactive session got `review_complete` only when its step
  attached it besides `request_review`; one that did not could open a review
  nobody closed but the page's chat. Every interactive session given
  `request_review` now gets `review_complete` by injection (`review_opener`); an
  automatic one still never does.
- **A page agent without a step** (§6.5). The proposal turned
  the chat on only once the page named a step, so a quick Q&A page needed a
  workflow made for it. The step is optional now (`Pages::AgentSetup`): without one
  the agent runs on the first runtime in its owner's order that can start
  (`CompanyMembership#default_agent_runtime`), with the default model, no
  instructions but the brief (its context says it has no step), and no skills,
  connectors, repositories, config items or assets. Its tools are the page's own,
  which come by injection: `page_reply`, `page_publish` for its page and
  `review_complete`; the `flow-canvas` skill comes with every page agent. Clearing a
  page's step no longer turns its chat off: the next session starts bare.
- **Pages from the personal MCP** (§6.6). Members make and
  change pages through their own agents as in the Pages section, with the same
  policy (`project_writable?`): `create_page` (canvas from `html`, one file, or from
  `upload_id`, a folder), `create_page_upload` (a signed slot to PUT a gzipped tar
  to, as `create_task_asset_upload`), `publish_page_version`, `update_page`
  (settings, chat, state, a new password) and `get_page`. Versions they publish have
  source `manual`. They return the page's password and its link with password: a
  page's settings show both to the same member, and a page is not a secret of the
  project. The Aixle Builder is not given them, so no password reaches an agent's
  transcript. Flow's page settings and these tools change a page through one
  module, `Pages::PageSettings`.
- **A page agent's setup is attached as a step session's is** (§6.5; found on
  staging). `Pages::Agent` handed the setup it resolved from the step to
  `SessionService.create_and_start` as ids a person picked, which are checked
  strictly on create. The integration a step's GitHub, GitLab, Bitbucket or Azure
  DevOps repository brings is one a person cannot attach, so the page agent of every
  step with such a repository was refused (`Integrations contains integrations of a
  provider that cannot be attached`), while the step itself ran. The setup now
  travels as `params[:resolved]`, attached after the save and scoped to the project,
  as a step's own session gets it: what that session would drop, such as an archived
  skill, is dropped here too, and does not refuse the start.
- **A page agent that cannot start pauses its page** (§6.5). A
  refused start was only logged: the queued message kept the chat at *Starting* for
  ever, and only Reset followed by Start showed why. Now a start that cannot succeed
  until someone changes a setting (no login for the runtime, a connector not
  connected, a page with no owner, a session the app refuses) pauses the page with
  the reason (`pages.paused_reason`). Flow's page screen shows it with **Turn back
  on**; visitors see the chat as paused, without the reason. Nobody is emailed (the
  pause after two failed sessions still emails the owner). Turning the page back on,
  or its chat on, clears the reason and delivers the messages that waited.
- **One screen for a page and its review** (§6.6, §6.9). The build had a Pages and a
  Reviews section, and a page and a review screen, each with its own comments, so the
  same round of feedback lived in two places and a question asked in a review waited
  for the verdict to be answered. The review is now a state of the page: one
  screen in Flow and one panel on the page itself, one draft, one discussion.
  `page_messages` gained `notes` and `reply_to_n` (threads are one level deep) for it.

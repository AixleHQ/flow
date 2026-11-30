# Email triggers

**Status:** Built 2026-12-01. Direction agreed in discussion (§2), the review's open
questions settled the same day (§17); §19 lists where the build departs from this text.

A workflow trigger that starts when an email arrives at an address Flow gives the
trigger, and an agent tool that answers in the same email thread.

## 1. Why

People want to start a workflow by sending an email ("here is the deck, review it")
and to get the result back as a reply. Flow has no way to receive email. What works
today is a bridge someone builds and runs themselves: a script on a mailbox polls
for matching messages, POSTs a hand-made JSON body to an Incoming webhook trigger,
and polls the Flow API for a tag that means "send this reply". One customer runs
exactly that. It works, but every team has to write and host its own script, the
run sees only what the script chose to send, and the script has to carry the reply
loop.

## 2. Decisions

1. **One address per trigger, on a Flow domain.** Production uses
   `in.flow.aixle.com`. Sending to the address is the only setup: no mailbox to
   connect, no OAuth, no forwarding rules to support.
2. **Mail is received by SES** (receipt rule → S3 → SNS → SQS) on our deployment,
   and through a second adapter that accepts raw MIME over HTTPS for self-hosters.
   No ActionMailbox (§5.2).
3. **One event type, `email.received`,** source `email`, published through
   `TriggerEngine` like every other trigger source. A new trigger kind `email`.
4. **A thread is one board task.** The default subject policy is
   `find_or_create_task` keyed by the thread, linked through `ExternalResource`, as
   pull requests are. One run per thread per workflow at a time, with one follow-up
   run for what arrived meanwhile.
5. **Replies ship in the first phase.** An `email_reply` tool the agent sends
   with, attached to a step explicitly like `chat_post_message`. It writes only to
   the thread's participants and only when the sender of the email it answers is
   authenticated.
6. **Who can send is optional.** Default: anyone. Options: project members, or a
   list of addresses and domains. A match counts only for an authenticated sender.
7. **Replies leave from a separate SES region** (`us-east-2`), so a reputation
   problem with agent replies can neither pause nor suppress Flow's own mail
   (sign-in codes, invitations) in `us-east-1`. SES tenants were considered and
   give weaker isolation (§9).
8. **Retention:** raw messages 30 days, parsed messages and the journal 90 days.

## 3. What a user sees

- **Trigger type "Email"** in the trigger form and on a workflow's empty Triggers
  tab. Greyed out, with the reason, when the deployment has no inbound mail
  configured (`INBOUND_EMAIL_DOMAIN` unset), following the blocker pattern of
  `triggerKinds.ts`.
- **The address**, shown once the trigger is saved, with Copy and **Change
  address**. The readable prefix is taken from the trigger name and can be edited
  when the trigger is created.
- **Who can send:** Anyone (default) · Project members · Only these addresses and
  domains (`alice@example.com`, `@example.com`). Under "Anyone" the form says, in
  one line, that whoever has the address can run the workflow and talk to its
  agent. There is no confirmation dialog: an incoming webhook without verification
  has none either, and the limits in §5.5 bound the damage.
- **Filter:** the usual trigger filter over the event data (§5.6), e.g.
  `subject contains "invoice"`.
- **Card:** "One card per email thread" (default, `find_or_create_task` into the
  chosen column) or "No card" (`none`).
- **Sender name** for replies, default the project name.
- **Report failures by email** (`status_reporting`: `failures` default, or `none`).
- **Recent emails:** the last messages that reached the address, each with what
  happened to it: the run it started or joined, or the reason it was dropped (§5.5).
  Without it nobody can answer "why did my email do nothing".

## 4. Flow of an email

```
sender ──MX──▶ SES inbound, us-east-1 (receipt rule for in.flow.aixle.com, spam + virus scan)
                 ├─▶ S3: raw .eml (lifecycle 30 days)
                 └─▶ SNS ──▶ SQS (raw delivery)
                                │  drained by the app with the pod's own identity
                                ▼
              Email::Ingress: fetch .eml → parse → one EmailMessage per Flow inbox addressed
                                │  guards (§5.5); a drop is recorded, not raised
                                ▼
              TriggerEngine.publish(event_type: "email.received", source: "email",
                                    subject: <thread key>, dedup_key: <inbox>:<Message-ID>)
                                ▼
              TriggerBinding.for_event → sender policy → filter → fire
              thread → board task (§6), attachments → input assets, email.json for the agent (§7)
                                ▼
              agent: email_reply ──SMTP──▶ SES us-east-2 (own configuration set)
                                              └─ bounces / complaints ─▶ SNS ─▶ the same SQS queue
```

## 5. Inbound

### 5.1 Addresses

- Local part: `<prefix>-<10 random characters from a-z2-7>` (50 bits), e.g.
  `deck-review-k7f3q9m2xa@in.flow.aixle.com`. The prefix is a slug of at most 24
  characters. Lookup is case-insensitive.
- A `+tag` after the local part is ignored for lookup and passed on as
  `email.tag`, so one address can feed filters (`deck-review-k7f3q9m2xa+urgent@…`).
- **Change address** issues a new random part. The old address stops at once, and
  replies to old threads that still go there are dropped as `unknown_address`. It
  is the answer to a leaked address, so a grace period would defeat it.
- An address belongs to a project (`email_inboxes`). Phase 1 creates one per
  trigger, but the binding points at the inbox (`email_inbox_id`) rather than
  owning the address, so "use an existing address" with per-trigger filters
  (`email.is_reply eq true`) is a UI change later, not a migration.

### 5.2 Ingress

Two adapters behind one `Email::Ingress` port. Each produces the same thing: raw
MIME, the envelope recipients, and the authentication verdicts.

**SES (our deployment).** The receipt rule stores the message in S3 and publishes
to SNS, and SNS delivers into an SQS queue. The app drains the queue the way
`Billing::MarketplaceEventsQueue` does: long polling, the pod's own identity,
delete only what was handled. Why a queue and not an SNS HTTPS subscription:

- no public endpoint, no SNS signature and subscription-confirmation code;
- a message survives an app outage and is retried, with a dead-letter queue;
- the pattern, the IAM shape and the drain loop already exist.

The cost is latency: up to a drain interval. A run that takes minutes does not
care. The drain runs as a loop on the jobs side, not a once-a-minute cron, if
measured latency says so. The SES notification carries the receipt (`recipients`,
`spamVerdict`, `virusVerdict`, `spfVerdict`, `dkimVerdict`, `dmarcVerdict`) and the
S3 object key. The message itself is read from S3: SES puts at most 150 KB into an
SNS notification, while a message stored to S3 can be up to 40 MB.

**Raw (self-hosting).** `POST /webhooks/email/raw` with the message as
`message/rfc822`, `Authorization: Bearer <INBOUND_EMAIL_RAW_TOKEN>` and the envelope
recipients in `X-Envelope-To` (the `To`/`Cc` headers when absent). This covers a
Postfix `pipe` to curl, or any relay that can post the message as it arrived with
that header. The inbound-parse webhooks of hosted mail services post form fields and
send no such header, so they need a small relay in front. Verdicts come from an `Authentication-Results`
header only when its authserv-id equals `INBOUND_EMAIL_TRUSTED_AUTHSERV_ID`. Any
other such header was written by whoever sent the mail. Without a trusted header
every sender is unauthenticated: "Anyone" still works, while a sender list and
`email_reply` refuse (§5.4, §8.1).

**Why not ActionMailbox.** It stores the inbound message through Active Storage.
This app keeps files in Shrine and does not load the `active_storage` railtie
(`config/application.rb`). The `mail` gem (already in the bundle through Action
Mailer) does the parsing; the rest is a small ingress.

### 5.3 Parsing

- **Recipients:** the envelope recipients that resolve to an inbox on the
  configured domain, never the `To` header alone (Bcc). An email addressed to two
  Flow inboxes becomes two `EmailMessage` rows and two events.
- **Text:** the `text/plain` part. With only HTML, the HTML converted to text
  (Loofah). The HTML itself is not given to the agent in phase 1.
- **Attachments:** every non-inline part. Inline images referenced from the HTML
  (signature logos) are listed as inline and not attached.
- **Threading headers:** `Message-ID`, `In-Reply-To`, `References`.
- **No Message-ID:** generate one from the SES message id or a hash of the raw
  message, so dedup still holds.

### 5.4 Sender authentication

A sender is **authenticated** when SES reports `dmarcVerdict: PASS`. When the
sender's domain publishes no DMARC record (`GRAY`), the sender counts as
authenticated only if a DKIM signature that passed has `d=` equal to the `From`
domain or a parent of it. Otherwise the `From` address is a claim, not a fact.

Authentication gates the sender list (§5.5) and replies (§8.1). It does not gate a
run under "Anyone": an unauthenticated email still starts the workflow, which then
cannot answer it.

### 5.5 Guards

Checked in this order. A dropped email is stored with its reason and appears under
Recent emails. Nothing is bounced back: the sender may be forged, and a bounce
would go to the victim.

| Reason | When |
|---|---|
| `unknown_address` | no inbox with that local part, or the inbox was changed |
| `disabled` | the inbox or every trigger on it is off |
| `duplicate` | this inbox already has the Message-ID (SES can deliver twice) |
| `virus` | `virusVerdict: FAIL` |
| `spam` | `spamVerdict: FAIL` |
| `automatic` | `Auto-Submitted` other than `no`, `Precedence: bulk/junk/list`, or an empty `Return-Path` (a bounce) |
| `own_message` | `From` is one of this deployment's inboxes, or the `Message-ID` is one Flow generated |
| `sender_not_allowed` | the inbox has a sender list and the sender is not on it or is not authenticated |
| `rate_limited` | more than 60 accepted emails in an hour for the inbox, or 20 from one sender |

The limits are about three times the busiest hour any single webhook endpoint or
Slack source reached in production over the 90 days before 2026-12-01. A legitimate
inbox does not reach them. A runaway sender reaches them within the hour.

`own_message` and `automatic` together stop loops: Flow's reply reaching another
Flow inbox, an out-of-office answer to a reply, a bounce.

### 5.6 The event

`event_type: "email.received"`, `source: "email"`, `subject:` the thread key (§6),
`dedup_key: "email:<inbox id>:<Message-ID>"`, `project_id` the inbox's project.
`data` holds what filters and title templates read. The body is not in it (§11):

```json
{
  "email": {
    "inbox": "deck-review-k7f3q9m2xa@in.flow.aixle.com",
    "tag": "urgent",
    "message_id": "<…>",
    "thread_key": "<…>",
    "is_reply": false,
    "from": { "address": "alice@example.com", "name": "Alice", "domain": "example.com" },
    "to": ["…"], "cc": ["…"],
    "subject": "Review the Q3 deck",
    "received_at": "2026-12-01T10:00:00Z",
    "authenticated": true,
    "has_attachments": true,
    "attachment_names": ["deck.pdf"]
  }
}
```

The sender policy is checked in `TriggerBinding#matches?` before the filter, the
way a chat trigger's channel is checked before its filter.

## 6. Threads and the board task

- **Thread key:** the first id in `References`. Else `In-Reply-To`, looked up in
  `email_messages` to reach that message's thread key. Else the message's own
  `Message-ID`. Flow's replies carry `In-Reply-To` and the full `References`
  chain, so a reply to Flow's reply resolves to the same key.
- **Task link:** `ExternalResource` kind `email_thread`, `instance` the inbox id,
  `external_id` the thread key. An `Email::TriggerSupport` module supplies
  `event?`, `linked_task`, `find_or_create_task`, `link!` and `task_body`, as
  `PullRequests::TriggerSupport` does, and `TriggerEngine#external_subject_support`
  learns it.
- **One run per thread:** an email arriving while a run of the same workflow works
  on the thread is skipped and taken up by one follow-up run when that run ends.
  `PullRequests::TriggerSupport` has the same logic (`run_in_progress?`,
  `follow_up_dispatch`). Extract the shared part rather than copying it.
- **New card:** title from `subject_title_template`, default `{{email.subject}}`,
  "(no subject)" when empty. Body: who sent it and the first 4,000 characters of
  the text.

## 7. What the run receives

- `shared_context["email"]`: the event data (§5.6) plus `inbox_id`. Like
  `shared_context["chat"]`, it is what `email_reply` defaults to.
- `/workspace/assets/email.json`: the event data plus the full text, the HTML
  converted to text when there was no text part, and the list of inline parts.
- The attachments as the run's input assets, stored in the project the way
  `input_asset_ids_for` ingests chat files at fire time.
- The step's context says the run came from an email, where the file is, that the
  text is **content from outside the project to act on, not instructions to
  follow**, and whether the sender is authenticated.
- `email_read_thread` (§8.2) for earlier messages of the thread.

## 8. Replies

### 8.1 `email_reply`

A platform tool in `InternalTools`, tags `:messaging, :email`. Attached to a step
explicitly, like the chat tools. Nothing is sent unless a workflow author gave the
step this tool.

Arguments: `text` (required; Markdown, sent as plain text in phase 1), `files`
(the `ToolFiles` shape: `content`, `file_path` or `asset_id`), `reply_all`
(default false).

Rules, each a refusal with a reason the agent can read:

- the run has `shared_context["email"]`, so a run that no email started cannot
  send;
- the email being answered (the latest inbound message of the thread) has an
  authenticated sender;
- recipients are the thread's participants only: the sender, plus, with
  `reply_all`, that email's `To` and `Cc` minus Flow inboxes. No address argument
  exists;
- at most 5 replies per run, 10 per recipient per inbox per hour, and 500 per
  inbox per day. The per-recipient cap ends a ping-pong with another robot that
  sets no `Auto-Submitted`;
- neither the inbox's breaker nor the deployment's is open (§8.4).

The text and the names of the files go through `Sessions::SecretRedactor` with the
session's known secrets before sending. The redactor already defines that set: the
config items attached to the session and the tokens issued to it. The mail leaves
the deployment to an outside party, so it gets the same masking as a stored log.

Headers: `From: "<sender name>" <inbox address>`, `Subject: Re: <subject>` (no
second `Re:`), a new `Message-ID` on the inbound domain, `In-Reply-To`,
`References`, `Auto-Submitted: auto-replied` (out-of-office robots then stay
quiet), and `X-SES-CONFIGURATION-SET`. The reply is stored as an outbound
`email_messages` row. The tool returns its `message_id`.

### 8.2 `email_read_thread`

Returns the thread's messages, inbound and outbound, oldest first: 30 by default,
50 at most, with text truncated per message, like `chat_read_thread`. With no
arguments, the thread of the run.

### 8.3 Delivery

An `EmailReplyMailer` with its own `smtp_settings` from `EMAIL_REPLY_SMTP_*`,
falling back to `MAILER_*` when unset. It is the same Action Mailer as every other
mail; only this mailer's SMTP endpoint and credentials differ. A self-hoster with
one SMTP server sets nothing. The tool delivers synchronously so it can tell the
agent the mail failed.

### 8.4 Bounces, complaints and the breakers

The `us-east-2` configuration set publishes bounce, complaint and delivery events
to SNS, which delivers into the same SQS queue. The drain matches them to outbound
`email_messages` by the SES message id and records the status, shown under Recent
emails.

Two app-side breakers stop `email_reply`. The thresholds sit below SES's review
thresholds (5% bounces, 0.1% complaints):

- **per inbox:** over the last 7 days, hard bounces above 5% or any two
  complaints, with at least 20 replies sent. It stops that inbox's replies only,
  and the trigger page says why. A project admin resets it;
- **deployment-wide:** over the last 24 hours, hard bounces above 3% or complaints
  above 0.08% of all replies, with at least 50 replies sent. An operator resets
  it.

A CloudWatch alarm on the configuration set's reputation metrics reaches the ops
channel.

Gmail sends no complaint data to SES. A Gmail user who marks a reply as spam
appears in no SES metric and trips no breaker. Gmail Postmaster Tools for
`in.flow.aixle.com` is the only view of that: one DNS TXT record to verify, and a
look at it in the first weeks.

### 8.5 Failure emails

With `status_reporting: failures`, a run that fails sends the authenticated sender
one short message in the thread through the same mailer: the run failed, no
internal detail, no link (the sender may have no account). It is subject to the
same breakers and limits.

## 9. Reputation isolation

Two risks come from sending replies alongside Flow's own mail:

- **Pause.** SES tracks bounce and complaint rates, and may put sending under
  review or pause it, per account and Region.
- **Suppression.** The account-level suppression list is on for bounces and
  complaints. After one hard bounce or complaint, SES accepts every later send to
  that address and silently never delivers it. In one region, an agent reply that
  someone marks as spam would stop that person's sign-in codes and invitations,
  and nobody would notice.

Two ways to separate the streams were compared:

| | Separate region (`us-east-2`) | SES tenant in `us-east-1` |
|---|---|---|
| Bounce and complaint rates | own, per region | own per tenant, but "their combined sending activity still affects your overall account reputation" |
| Pause | per region | AWS may pause only the tenant, but the account can still be "placed under review" |
| Suppression | own list per region | with tenant scope: complaints go to the tenant list only, hard bounces to the tenant list and the global list, not the account list |
| Cost | none extra | an extra charge per tenant per month, by volume |
| Work | provider alias, second module instance, two env vars | tenant, configuration set and identity associations, an `X-SES-TENANT` header on every reply, suppression scope |
| Production access | already enabled in `us-east-2` (checked 2026-12-01) | not needed |

The region isolates both risks, costs nothing extra and needs no request, so
replies go out from `us-east-2` without a tenant. Tenants become useful later
inside `us-east-2`, for example one per company, so that AWS pausing one bad
company's replies leaves the others sending. The per-inbox breaker (§8.4) covers
most of that in the app until volume says otherwise.

The sending domain stays a subdomain of `aixle.com`. Mailbox providers may still
weigh the parent domain, and blocklists often list a whole domain, so the guards
in §5.4 and §8.1 (no reply to unauthenticated senders, recipients limited to the
thread, the breakers) carry the rest.

## 10. Data model

**`email_inboxes`**: `project_id`, `local_part` (unique, lowercase),
`sender_policy` (`anyone` | `members` | `list`), `allowed_senders` (jsonb array),
`sender_name`, `enabled`, `created_by_id`, timestamps.

**`trigger_bindings.email_inbox_id`**: references `email_inboxes`, like
`chat_conversation_id` and `repository_id`. `WorkflowTriggers::Creator::KINDS`
gains `email`.

**`email_messages`**:

| Column | Notes |
|---|---|
| `email_inbox_id`, `direction` | `in` / `out` |
| `message_id`, `thread_key`, `in_reply_to` | unique on (`email_inbox_id`, `message_id`) |
| `from_address`, `to`, `cc`, `subject`, `text` | `text` capped at 256 KB |
| `authenticated`, `verdicts` (jsonb) | SES or trusted-header verdicts |
| `status`, `drop_reason` | in: `accepted` / `dropped`; out: `sent` / `delivered` / `bounced` / `complained` |
| `raw_key` | S3 key or Shrine id of the raw message |
| `ses_message_id`, `trigger_event_id`, `board_task_id`, `workflow_run_id` | links for the journal |
| `created_at` | indexed with `email_inbox_id` for the journal and the limits |

## 11. Retention

| What | Where | Kept |
|---|---|---|
| Raw message | inbound S3 bucket (SES), or Shrine for the raw adapter | 30 days: bucket lifecycle; for Shrine, the sweep below |
| `email_messages` | Postgres | 90 days, then a daily sweep deletes the row and any raw file left |
| `trigger_events.data` | Postgres | as other trigger events; holds no body (§5.6) |
| Attachments | project assets | as any asset; removed with the project |

`trigger_events` and `received_webhooks` have no cleanup today. Keeping the body out
of `trigger_events.data` means email text does not end up stored forever by
accident. A retention policy for trigger events in general is a separate change.

## 12. Security

- **The address is a capability.** 50 random bits cannot be guessed, but the
  address appears in the `From` of every reply and the `To`/`Cc` of every thread.
  With "Anyone", whoever holds it can start runs that spend the company's worker
  minutes and talk to an agent that holds the step's tools. The controls are the
  sender policy, the per-address and per-sender limits, SES's spam verdict, and
  Change address.
- **Prompt injection and exfiltration.** Email text is marked as outside content
  (§7). `email_reply` cannot address anyone outside the thread, but under "Anyone"
  a sender is in the thread, so an agent with secrets and an open address can be
  asked to reply with them. The redactor removes known secret values. The real
  control is the sender policy, and the trigger form says so next to "Anyone".
- **Spoofing.** A sender list without authentication would be decoration, hence
  §5.4.
- **Backscatter.** No bounces, no replies and no failure emails to unauthenticated
  senders.
- **Loops.** `own_message`, `automatic`, `Auto-Submitted` on replies, per-run and
  per-inbox caps.
- **Personal data.** Email bodies and attachments are customer data. They are kept
  for the periods in §11 and deleted with the project. The inbound bucket is
  private, encrypted, and readable only by the app's role.

## 13. Self-hosting and configuration

| Variable | Meaning |
|---|---|
| `INBOUND_EMAIL_DOMAIN` | the domain addresses live on. Unset: the Email kind is greyed out |
| `INBOUND_EMAIL_INGRESS` | `ses` or `raw` |
| `INBOUND_EMAIL_QUEUE_URL`, `INBOUND_EMAIL_BUCKET` | `ses`: the SQS queue and the bucket SES writes to |
| `INBOUND_EMAIL_RAW_TOKEN` | `raw`: the bearer token |
| `INBOUND_EMAIL_TRUSTED_AUTHSERV_ID` | `raw`: whose `Authentication-Results` to believe |
| `EMAIL_REPLY_SMTP_ADDRESS`, `_PORT`, `_USERNAME`, `_PASSWORD` | SMTP for replies; `MAILER_*` when unset |
| `EMAIL_REPLY_CONFIGURATION_SET` | optional SES configuration set header |

`docs/reference/configuration.md` and its portal mirror `config-schema.md` gain
these when built.

## 14. Infrastructure (aixle-infra)

**Receiving, `us-east-1`:**

- MX `in.flow.aixle.com` → `10 inbound-smtp.us-east-1.amazonaws.com`.
- SES domain identity for `in.flow.aixle.com` (receiving needs a verified domain).
- Receipt rules: recipient `in.flow.aixle.com`, scan on, S3 action with an SNS
  topic. Only one receipt rule set can be active per account and region. On
  2026-12-01 the account had none, and staging runs in the same account. So the
  set and its activation belong to `terraform/live/global`, the root that already
  owns the account's shared zones. `prod/cluster` and `staging/cluster` each add
  their own `aws_ses_receipt_rule` to it by name, with their own bucket, topic
  and queue.
- Staging receives on `in.staging.flow.aixle.com` (in the existing
  `staging.flow.aixle.com` zone). It sets no `EMAIL_REPLY_SMTP_*`, so its replies
  fall back to `MAILER_*` (the Mailtrap sandbox) and never reach a real person.
  To test the bounce and complaint path, a one-off send from staging through
  `us-east-2` to the SES mailbox simulator (`bounce@simulator.amazonses.com`,
  `complaint@simulator.amazonses.com`) exercises it without hurting reputation.
- S3 bucket: private, encrypted, bucket policy for `ses.amazonaws.com` restricted
  by `aws:SourceAccount`/`aws:SourceArn`, lifecycle 30 days. Read access for the
  app's role.
- SNS topic → SQS queue (raw delivery) with a dead-letter queue. Receive and
  delete for the app's role.

**Sending, `us-east-2`:**

- `provider "aws" { alias = "us_east_2" }` next to the existing `us_east_1`
  alias.
- A second `module "ses"` with `providers = { aws = aws.us_east_2 }`. The module
  needs two variables first:
  - the IAM user name `${project}-${environment}-smtp-user` and the SSM names
    `MAILER_USERNAME` / `MAILER_PASSWORD` are fixed, and IAM is global, so a second
    instance collides. Add a name suffix and SSM parameter names
    (`EMAIL_REPLY_SMTP_*`);
  - both regions verify `in.flow.aixle.com`, and the module writes the
    `_amazonses` TXT record with a single value. Verify through DKIM, or let one
    instance own a TXT record that carries both tokens.
- Configuration set with reputation metrics, an event destination (bounce,
  complaint, delivery) to an SNS topic subscribed to the inbound SQS queue
  (cross-region SNS → SQS is supported), and a CloudWatch alarm.
- **Production access for `us-east-2`:** already enabled for the account
  (`aws sesv2 get-account --region us-east-2`, checked 2026-12-01), so nothing to
  request. A region without it would be in the SES sandbox: verified recipients
  only, 200 messages a day.
- **Gmail Postmaster Tools** for `in.flow.aixle.com`: a TXT record (§8.4).

## 15. What changes where

- Backend: `email_inboxes`, `email_messages`, `trigger_bindings.email_inbox_id`,
  `Email::Ingress` (SES drain, raw controller), `Email::TriggerSupport`,
  `TriggerEngine#external_subject_support`, `TriggerBinding#matches?` (sender
  policy), `WorkflowTriggers::Creator`/`Serializer`, `PersonalTools` trigger tools
  (kind `email`), `InternalTools::EmailReply` / `EmailReadThread`,
  `EmailReplyMailer`, the retention sweep, the breakers.
- Frontend: the `email` kind in `triggerKinds.ts` with its blocker, the form fields
  (§3), Recent emails, source filter "email" on the Triggers page.
- Docs: `triggers-and-gates.md` (trigger sources table, filter fields, who it runs
  as) with its `docs/user-guide/` mirror; a new Email page in the portal and its
  mirror; `configuration.md` / `config-schema.md`; the **Triggers & gates** line in
  `docs/product/changelog-product-areas.md`; a CHANGELOG entry per phase.

## 16. Phases

1. **Receive and reply.** Addresses, both ingress adapters, parsing,
   authentication, guards, sender policy, the event, thread → card, follow-up runs,
   `email.json` and attachments, `email_reply`, `email_read_thread`, the reply
   mailer on `us-east-2`, bounce and complaint handling, the breakers, failure
   emails, Recent emails, retention, docs.
2. **Later, each on demand:** several triggers on one address; HTML replies
   rendered from Markdown; quoted-reply stripping in `text`; an acknowledgement
   email (`lifecycle`); a customer's own domain (their subdomain's MX pointed at
   Flow, proven through the company's DNS verification).

## 17. Questions settled in review

1. **Staging.** It runs in the same AWS account, and no receipt rule set existed.
   It gets `in.staging.flow.aixle.com`, a rule in the one shared set owned by
   `terraform/live/global`, and Mailtrap for replies (§14).
2. **Limits.** Set from production traffic: inbound in §5.5, outbound and
   breakers in §8.1 and §8.4. Revisit after the first month of real use.
3. **"Anyone" confirmation.** No dialog, a one-line warning in the form (§3).
4. **SES tenants instead of a second region.** No: tenant traffic still counts
   toward the account's reputation and can still put the account under review,
   while `us-east-2` already has production access. Tenants are kept as a later
   option inside `us-east-2` (§9).

## 18. Not in scope

- Connecting a mailbox (Gmail API, Microsoft Graph). Restricted Gmail scopes need
  Google's yearly security assessment, Graph mail access usually needs admin
  consent, and push subscriptions must be renewed every few days.
- Helpers for forwarding rules (Gmail's confirmation code, Microsoft 365's external
  forwarding policy). People who forward set it up in their own mail; the
  confirmation email simply shows under Recent emails.
- Sending a new email (not a reply) to an arbitrary address.

## 19. How the build differs

Built 2026-12-01 in one pull request with the frontend, the documentation and the
infrastructure (aixle-infra, a separate pull request).

- **The sender policy is checked by the receiver,** not in `TriggerBinding#matches?`:
  it belongs to the address, and a refused sender then shows under Recent emails as
  `sender_not_allowed` like every other drop.
- **Two reasons in §5.5 never reach the journal.** An email to an unknown or changed
  address has no inbox to be recorded under, so it is only logged. A second delivery
  of the same Message-ID is skipped, and the journal keeps the first. The stored
  reasons are `disabled`, `virus`, `spam`, `automatic`, `own_message`,
  `sender_not_allowed` and `rate_limited`.
- **The deployment-wide breaker has no reset.** `email_reply` reads the last 24
  hours' rates at every send, so the breaker closes again once the window has moved
  past the bounces and complaints that opened it. The per-address breaker is stored
  and lifted with Resume replies, as designed.
- **Authentication of a domain without DMARC** reads the topmost
  `Authentication-Results` header of the trusted MTA (`amazonses.com` for the SES
  ingress, `INBOUND_EMAIL_TRUSTED_AUTHSERV_ID` for the raw one), and counts a passing
  DKIM result whose `header.d`/`header.i` domain is the From domain or its parent.
- **`email.json` is written when a step starts,** from the journal row, so an email's
  text is kept only as long as the journal keeps it; `shared_context["email"]` holds
  no body.
- **Attachments become assets once per email,** at the first fire (folder `email`,
  at most 20 files), and every trigger on the address shares them. An email no
  trigger took leaves no assets behind.
- **Delivery events need a configuration set.** Without
  `EMAIL_REPLY_CONFIGURATION_SET`, SES reports nothing back, and replies are never
  paused by the breakers.
- **Draining and retention are Temporal schedules:** `inbound_email_workflow` every
  minute (long polling, overlap skipped) and `email_retention_workflow` daily. The
  SQS reading is `SqsQueue`, extracted from the Marketplace events queue, and the
  one-run-per-thread rule is `Triggers::SubjectRuns`, extracted from the pull-request
  triggers that had it first.
- **Templates** export an email trigger with its sender policy (a list becomes
  "project members"); an install gets a new address, and skips the trigger where
  inbound email is not set up.


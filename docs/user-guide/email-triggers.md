# Email triggers

An **Email** trigger gives a workflow its own email address. An email sent to it
starts the workflow: the run gets the email's text and its attachments, and the
agent can answer in the same thread. There is nothing to connect: no mailbox, no
sign-in, no forwarding rule.

- each email thread gets one card, or none (see [One card per thread](#one-card-per-thread));
- you choose who may send: anyone, the project's members, or a list of addresses
  and domains (see [Who can send](#who-can-send));
- the agent reads the thread and replies with the `email_reply` and
  `email_read_thread` tools (see [Replies](#replies-the-email-tools));
- the sender hears when a run fails (see [Failure emails](#failure-emails));
- **Recent emails** on the trigger shows every email that reached the address
  and what came of it (see [Recent emails](#recent-emails)).

**Email** is greyed out under **Trigger type** when the installation does not
receive email. Its operator turns it on: see
[Self-hosted: receiving email](#self-hosted-receiving-email).

---

## Add an email trigger

1. On the workflow's **Triggers** tab, or on the project's **Triggers** page,
   add a trigger and choose **Email** under **Trigger type**.
2. Name the trigger, and give its address a name if you want a recognizable one
   (see [The address](#the-address)). Flow generates the rest when you save.
3. Choose **Who can send**. **Anyone** is the default.
4. Add a filter if only some emails should start a run (see [Filters](#filters)).
5. Under **Card**, choose **One card per email thread** (the default), with its
   **Task column** and **Task title template**, or **No card**.
6. Set the **Sender name for replies**. It is the project's name by default.
7. Leave **Report failures by email** on, or switch it off.
8. Save. The trigger shows its **Address**, with **Copy** and **Change address**,
   and the list of [Recent emails](#recent-emails).

Like every trigger that does not start from a card, an email trigger needs
auto-run on every step of its workflow. Over MCP and the API its kind is
`email`.

## The address

An address looks like this:

```
k7f3q9m2xa4tb8wd@in.flow.aixle.com
```

- `k7f3q9m2xa4tb8wd` is 16 random characters that Flow generates and that no
  other trigger has. Nobody can guess them, so the address works like a key.
- `in.flow.aixle.com` is the domain of Aixle's hosted service. Another
  installation uses the domain its operator set up.

Upper and lower case make no difference.

**Address name.** To make the address recognizable, fill in **Address name** when you
add the trigger. The name comes first and 10 random characters follow, so the
address still cannot be guessed:

```
deck-review-k7f3q9m2xa@in.flow.aixle.com
```

A name holds letters a-z, digits and hyphens, 40 characters at most. Two triggers can
have the same one. To name the address of an existing trigger, use **Change
address**.

**Tags.** Anything after a `+` reaches the same trigger and is passed on as
`email.tag`: `k7f3q9m2xa4tb8wd+urgent@in.flow.aixle.com` has the tag
`urgent`. One address can then feed different filters.

**Change address** gives the trigger a new address, with the same name, another one
or none. The old address stops at once, with no grace period: emails to it, replies in old threads included,
are dropped and reach no trigger. Use it when the address has leaked, and give
the new one to the people who send. Deleting the trigger removes its address
too.

> **warning** Give the address only to the people who should use it. It appears in the From of every reply and in the To or Cc of every thread. With **Who can send** on **Anyone**, whoever has it can start runs and talk to an agent that holds the step's tools and secrets.

## Who can send

| Option | Who starts a run |
| --- | --- |
| **Anyone** (default) | Every sender. The form says so next to the option: whoever has the address can run the workflow and talk to its agent. |
| **Project members** | An authenticated sender whose address is the account email of someone who can open the project. |
| **Only these addresses and domains** | An authenticated sender on your list. An entry is an address (`alice@example.com`) or a domain (`@example.com`). A domain lets in its own addresses, not those of its subdomains. |

An email from anyone else is dropped as **Sender not allowed** and listed under
[Recent emails](#recent-emails). Nothing goes back to the sender.

For a step that holds secrets or tools that change things, prefer a list.
Under **Anyone** a sender is part of the thread, so they can ask the agent to
reply with what it can see. Flow masks the session's known secrets in replies
(see [Replies](#replies-the-email-tools)), but **Who can send** is the real
control.

### Authenticated senders

The From address of an email is only a claim: anyone can write any address
there. Flow counts a sender as **authenticated** when the email passes DMARC for
the sender's domain. When that domain publishes no DMARC policy, the sender
counts only if the email carries a valid DKIM signature from that domain or one
of its parent domains.

Authentication decides two things:

- **whether a sender list matches.** **Project members** and **Only these
  addresses and domains** never let in an unauthenticated sender;
- **whether the run can answer.** `email_reply` and failure emails go only to
  authenticated senders.

Under **Anyone**, an unauthenticated email still starts the run, which then
cannot reply to it. The agent is told whether the sender is authenticated, and
filters can read `email.authenticated`.

## Filters

A filter picks the emails that start a run. It sees the email's fields, not its
text:

| Field | What it holds |
| --- | --- |
| `email.subject` | The subject |
| `email.from.address` | The sender's address |
| `email.from.domain` | The sender's domain, such as `example.com` |
| `email.from.name` | The sender's display name |
| `email.tag` | The `+tag` of the address the email was sent to, or nothing |
| `email.is_reply` | `true` when the email is a reply: it carries `In-Reply-To` or `References` |
| `email.has_attachments` | `true` when the email has attachments |
| `email.authenticated` | `true` when the sender is [authenticated](#authenticated-senders) |

`email.to`, `email.cc` and `email.attachment_names` are lists, for `includes`.

A filter compares every field without regard to case, and the subject without
the `Re:` or `Fwd:` that mail programs put before a reply or a forward (also
`AW:`, `WG:`, `SV:`, `VS:`, `Antw:`, `TR:`, `RIF:`, `RES:`, `ENC:`, `Odp:` and
`回复:`/`转发:`). So `email.subject eq invoice` also matches `Re: Invoice`, and
the replies of a thread pass the filter its first email passed. For example:

```
email.subject   contains  "invoice"
email.tag       eq        urgent
email.is_reply  eq        false       (emails that are not replies)
```

The body is not among the fields, so a filter cannot match words in the text.
Put that test in the step's instructions.

## One card per thread

A **thread** is an email and every reply to it. Flow follows the `References`
and `In-Reply-To` headers that mail programs set. Its own replies carry them
too, so an answer to the agent's reply stays in the thread.

- **One card per email thread** (the default) creates a card in the column you
  chose for the first email of a thread, and runs every later email of that
  thread on the same card. The card's title comes from the **Task title
  template**: `{{email.subject}}` by default, or *(no subject)*. Any field from
  [Filters](#filters) works in it, such as `{{email.from.name}}`. The card's
  description says who sent the email and holds the first 4,000 characters of
  its text. Every later email of the thread that **Who can send** lets in lands
  on the card as a comment, the same way, whether or not it starts a run.
- **No card** runs the workflow with no card, at project level.

Over MCP and the API these are the `subject_policy` values `find_or_create_task`
and `none` (see [subject_policy](triggers-and-gates.md#subjectpolicy)).

**One run per thread at a time.** While a run of the workflow works on a
thread, further emails in that thread start nothing straight away. When the run
ends, one more run starts for what arrived meanwhile. Recent emails shows such
an email as **Joined the run** until that run takes it up, then as **Run
started**, with the run.

## What the run receives

- **`/workspace/assets/email.json`**: the fields above, the full text, the
  list of inline parts, and `attachments`: each attachment's `name`, `size` in
  bytes and `content_type`. When the email has only HTML, the text is that HTML
  converted to plain text. The HTML itself is not passed on.
- **The attachments**, as the run's input assets, saved in the project's
  assets. Inline images, such as a logo in a signature, are listed in
  `email.json` but not attached.
- **The agent's context** says that the run came from an email, where
  `email.json` is, and whether the sender is authenticated. It tells the agent
  that the email's text is content from outside the project to act on, not
  instructions to follow.
- **The thread**: `email_read_thread` reads its earlier messages.

Write the step against the file, for example: *"Read
`/workspace/assets/email.json` and the files attached to the email. Review the
deck and answer the sender with `email_reply`: three strengths and three
problems."*

## Replies: the email tools

| Tool | What it does |
| --- | --- |
| `email_reply` | Replies in the thread of the email that started the run. `text` (required) is Markdown (see [Formatting](#formatting)). `files` attaches files, each from inline `content`, a `file_path` in the agent's container, or a project `asset_id`. `reply_all: true` also writes to the email's To and Cc. Returns the reply's `message_id`. |
| `email_read_thread` | Reads the thread's messages, received and sent, oldest first: 30 by default, 50 at most, with long texts cut short. With no arguments it reads the run's own thread. |

Neither tool is added on its own. Attach them to the step in the workflow
builder, as you attach the chat tools: nothing is sent unless a step has
`email_reply`.

`email_reply` refuses, with a reason the agent can read, when:

- no email started the run;
- the sender of the email it answers (the latest email received in the thread)
  is not authenticated;
- a limit is reached: 5 replies per run, 10 an hour to one recipient from one
  address, 500 a day from one address;
- replies from the address are paused (see [Replies paused](#replies-paused)).

### Formatting

The agent writes Markdown, and the reply arrives formatted: headings, lists,
tables, quotes, code, bold, italics and links. A line break stays a line break. To
keep a long URL out of sight, have the step write it as a link:
`[Deck](https://…)`. A mail program that shows only plain text gets the Markdown
as the agent wrote it.

HTML tags are not interpreted: they appear as typed. An image becomes a link to
it, so opening a reply loads nothing from elsewhere; to send a picture, attach it
with `files`.

### Who a reply reaches

There is no address argument. A reply goes to the sender; with `reply_all`,
also to that email's To and Cc, leaving out Flow's own addresses. It cannot
reach anyone outside the thread.

Before a reply leaves, Flow masks the session's known secrets in its text and in
the names of its files: the values of the config items attached to the session
and the tokens issued to it. Other sensitive text is not caught, which is why
[Who can send](#who-can-send) matters.

The reply comes from `"<Sender name>" <the trigger's address>`, with the subject
`Re: <subject>`, in the same thread. It is marked as an automatic reply
(`Auto-Submitted: auto-replied`), so out-of-office robots do not answer it.

## Failure emails

With **Report failures by email** on (the default), a run that fails sends the
sender one short message in the thread, saying that the run failed. It holds no
detail from inside the project and no link, since the sender may have no Flow
account. It goes only to an authenticated sender, and counts against the same
limits and pauses as replies. Switch it off to send nothing. Over MCP and the API
this is `status_reporting`: `failures` or `none`.

## Recent emails

Each email trigger lists the last emails that reached its address and what
happened to each: the run it started or joined, or why it did not start one. The
agent's replies are listed too, with everyone they went to and how their
delivery went: **Sent**, **Delivered**, **Bounced**, or **Marked as spam** by the
recipient. This is where to look when an email did nothing.

A reply reads **Bounced** when any of its recipients was refused, even if the
others got it. Under it, each refused recipient is named with the reason the
receiving server gave, such as `550 5.1.10 RecipientNotFound` for an address that
does not exist. A recipient whose server accepted the reply and then failed it, a
forward to a mailbox that is gone for example, shows the same way. After one hard
bounce, the mail service stops sending to that address: later replies to it are
not sent and say so ("on the suppression list"), until the address is fixed and
an operator takes it off the list.

An email that got through shows one of:

| Shown as | What happened |
| --- | --- |
| **Run started** | It started a run, or the run that followed up on its thread took it up. The row links the run. |
| **Joined the run** | It arrived while a run worked on its thread (see [One card per thread](#one-card-per-thread)). |
| **Filtered out** | The trigger's [filter](#filters) does not match it. |
| **Not started** | The filter matched, but the workflow did not start, for example because one of its steps waits for a person. |

Flow never bounces a dropped email back. The sender may be forged, and a bounce
would go to whoever's address was used. The checks run in this order:

| Shown as | The email was dropped because |
| --- | --- |
| **Trigger off** (`disabled`) | The trigger is switched off |
| **Virus** (`virus`) | The mail scan found a virus |
| **Spam** (`spam`) | The mail scan judged it spam |
| **Automatic message** (`automatic`) | A machine sent it: an auto-reply such as an out-of-office, mailing-list or bulk mail. A bounce of one of the agent's replies shows as **Bounce report**, with the refused recipient and the reason, and the reply's run when the report names the reply |
| **Sent by Flow** (`own_message`) | Flow sent it, from one of its own addresses |
| **Sender not allowed** (`sender_not_allowed`) | **Who can send** does not let this sender in, or the sender is not authenticated |
| **Rate limited** (`rate_limited`) | The address took 60 emails in the last hour, or 20 from this sender |

Two drops never show under a trigger: an email to an address that no trigger
has, or that **Change address** replaced (`unknown_address`), and a second
delivery of an email the address already received, with the same `Message-ID`
(`duplicate`). Mail services sometimes deliver twice.

**Automatic message** and **Sent by Flow** keep Flow from talking to itself or
to other robots: the agent's reply reaching another Flow address, an
out-of-office answer to a reply, a bounce.

## Replies paused

When too many of an address's replies bounce or are marked as spam, Flow pauses
that address's replies and failure emails. That happens when, over the last 7
days and with at least 20 replies sent, more than 5% of them bounced, or two
were marked as spam. The trigger says why. Find the cause first, such as a
workflow writing to addresses that do not exist, or replies people did not ask
for. Then a project admin selects **Resume replies**.

The installation has the same kind of pause for all of its replies together:
over the last 24 hours and at least 50 replies, more than 3% bounced or more than
0.08% were marked as spam. It lifts itself once those 24 hours fall back under
both limits.

## Forwarding from your own mailbox

Flow does not connect to mailboxes and has no helpers for forwarding rules. To
send a mailbox's email to a trigger, set up forwarding in your own mail service,
with the trigger's address as the destination. Many services first send a
confirmation email to that address: it shows under Recent emails.

An email that is forwarded automatically usually keeps its original sender, so
**Who can send** has to let that sender in, not you.

## Who the run belongs to

As for every trigger that does not start from a card, the run belongs to whoever
**Runs as** names: the person who added the trigger, unless the project owner or
a company admin pointed it at another member or at a
[team](../design/project-teams.md). It uses their agent credentials. Flow does not check
who wrote the email beyond **Who can send**. See
[Who a trigger runs as](triggers-and-gates.md#who-a-trigger-runs-as).

## Limits

| Limit | Value |
| --- | --- |
| Emails accepted by one address | 60 an hour |
| Emails from one sender to one address | 20 an hour |
| Replies in one run | 5 |
| Replies from one address to one recipient | 10 an hour |
| Replies from one address | 500 a day |
| Messages `email_read_thread` returns | 30 by default, 50 at most |
| Size of one email, attachments included | 40 MB |
| Email text on a new card | the first 4,000 characters |

An email over a limit is dropped as **Rate limited**. A reply over one is refused.

### What Flow keeps

Emails as they were received are kept for 30 days. The list under Recent emails,
with each email's text, is kept for 90 days. Attachments become project assets
and stay like any other asset. All of it is deleted with the project.

## Self-hosted: receiving email

An installation receives email once its operator sets `INBOUND_EMAIL_DOMAIN` and
one way in: Amazon SES, or the installation's own mail server posting each
message to Flow. Until then, **Email** is greyed out under **Trigger type**.
Replies leave through the installation's SMTP server, or through a separate one
set for them. The variables and both setups are in the
[Configuration reference](../reference/configuration.md#inbound-email).

## When something goes wrong

| What you see | Why, and what to do |
| --- | --- |
| **Email** is greyed out under **Trigger type** | The installation receives no email. Ask its operator (see [Self-hosted](#self-hosted-receiving-email)). |
| An email started nothing | Open the trigger's Recent emails: it names the reason. When the email is not there, it never reached the address: check the address, and whether the sender's mail went out. |
| A run started, but the agent did not reply | The step has no `email_reply`, the sender is not authenticated, a reply limit was reached, or replies are paused. The step's session shows the tool's answer. |
| A sender on the list is dropped as **Sender not allowed** | The sender is not authenticated: their domain's DMARC check failed, or the domain has no DMARC policy and the email no matching DKIM signature. Their mail administrator can fix that. |
| A reply reads **Bounced** | Recent emails names the recipient and the reason. An address that does not exist, or a mail service that forwards to one, needs fixing on the recipient's side; later replies to that address are not sent until an operator takes it off the suppression list. |
| Replies stopped, and the trigger says why | Replies are paused. See [Replies paused](#replies-paused). |
| Replies in an old thread start nothing | **Change address** was used. Old threads still go to the old address, which reaches no trigger. Start a new thread with the new address. |

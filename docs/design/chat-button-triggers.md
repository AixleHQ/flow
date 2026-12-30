# Chat button triggers

**Built 2026-11-30.** Slack only. The user-facing description is in
[user-guide/slack.md](../user-guide/slack.md#buttons-a-click-starts-a-workflow).

**Related:** [teams-integration.md](./teams-integration.md) (the messaging port, `chat.message`,
status cards), [shared-chat-workspaces.md](./shared-chat-workspaces.md) (one workspace, several
companies; the `chat_messages` ledger).

## 1. Problem

Agents could post Slack Block Kit messages but not buttons: `chat_post_message` refused
`actions` blocks, because the interactivity endpoint answered only the **Run workflow** shortcut.
A team building a review process had people type `@app approve PR-123` instead of clicking
**Approve**. They asked for a trigger on `block_actions` that passes the clicker's user ID, the
action ID and the button value to a workflow.

## 2. Shape

A click is a trigger event, like a mention. It is a new event type, `chat.action`, beside
`chat.message`, so everything chat triggers already have applies: one channel per trigger,
**Runs as**, subject policy, the status card in the thread, the run's `shared_context.chat`.

A click does not continue the run that posted the button. It starts a new run of whichever
workflow listens for that button. The button's `value` carries what the new run needs (a pull
request, a card), and the event names the run that posted the message (`origin`). Pausing a run
until a person answers in Slack is a separate feature: it needs branching on the answer and a
Temporal signal, and nothing here blocks it.

```
agent run (A) ── chat_post_message(actions/buttons) ─▶ Slack ─ click ─▶ /webhooks/slack/interactions
                         │ ChatMessage(project, run A)                          │ ReceivedWebhook, 200 at once
                         ▼                                                      ▼
                 Chat::ActionRouter ◀── Webhooks::ProcessEventJob ◀── SlackProvider.normalize_action
                         │ the message's project only; who clicked; decision lock
                         ▼
                 TriggerEngine.publish(chat.action) ─▶ button trigger ─▶ run B (context: click + origin)
                         │
                         └─▶ chat.update: the button block becomes "<@U…> chose *Approve* · run #B"
```

## 3. Decisions

1. **A click reaches only the project whose run posted the message.** Messages fan out to every
   company that connected the channel; clicks do not. `chat_messages` now keeps `project_id` and
   `workflow_run_id` next to `company_id`, written by `chat_post_message` and `chat_update_message`.
   A click on a message with no project (a status card, a message from before this change, another
   company's) is dropped without a word. So a trigger in another company, or another project, can
   never catch a button or read its value.
2. **Who may click is the trigger's choice: `clickable_by`.** `project_members` (the default) lets
   in a Slack account linked (`ChatIdentity`, Sign in with Slack) to an Aixle account that can open
   the project (`Project#accessible_by?`). `anyone` lets in everyone in the channel. Message
   triggers check nobody; a button usually stands for a decision, so the default is strict. An
   unlinked clicker is sent the account-link URL; the run still belongs to **Runs as**, and the
   clicker is data in the run's context. Conditions on `aixle_user_id`, `actor.*` or `user` narrow
   this further. They are checked with `clickable_by`, not with the button's own conditions, so a
   person they leave out hears that, not that the button is unconnected. The account link is offered
   only when linking could let the person in, so not when the trigger names other Slack accounts.
3. **The first decisive click closes the block: `lock_buttons`, on by default.** The block is
   claimed in one SQL statement (`chat_messages.decisions`, keyed by `block_id`) before the run
   starts, and given back if no run started and none is left to the outbox relay. Once a run
   started, Flow redraws the message with `chat.update`, replacing the block with who chose what
   and a link to the run. A later click is answered privately: *"<@U…> already chose Approve
   here."* With the lock off every click starts a run and the buttons stay.
4. **The trigger names the button.** A `chat.action` trigger must carry an `action.id` condition
   (equality, `starts_with`, `regex`, …), and may add `action.value`. Without one it would start on
   every click on any of the project's messages in the channel.
5. **Slack only.** Teams `Action.Submit` / `Action.Execute` stay refused in agent cards; the
   `adaptiveCard/action` invoke serves only the `/run` card. The event contract is
   messenger-neutral, so Teams can produce `chat.action` later without changing triggers.
6. **Only buttons.** `chat_post_message` accepts `actions` blocks whose elements are buttons with
   an `action_id` (≤ 255 characters) and an optional `value` (≤ 2000). Link buttons (`url`) need no
   trigger and get no answer. `input` blocks, selects, date pickers and non-image section
   accessories are refused with a message naming the block. After posting, the tool warns when no
   enabled button trigger in the project listens for a button in that channel.
7. **Nobody else hears about a failed click.** The channel sees nothing; the clicker gets an
   ephemeral message: the button isn't connected, they may not click, they must link their
   account, someone already decided, or no run started.

## 4. Data

| Where | What |
| --- | --- |
| `chat_messages.project_id`, `.workflow_run_id` | the project and run that posted the message; FK `on_delete: nullify` |
| `chat_messages.decisions` | `{ block_id => { action, label, by, click, at, run_id, url } }` |
| `trigger_bindings.clickable_by` | `project_members` (default) or `anyone` |
| `trigger_bindings.lock_buttons` | default `true` |

The `chat.action` event data:

```json
{
  "provider": "slack", "workspace": { "id": "T…" },
  "conversation": { "id": "C…", "type": "channel" }, "thread_id": "…", "message_id": "<message ts>",
  "actor": { "id": "U…" }, "aixle_user_id": 42,
  "action": { "id": "review_approve", "block_id": "review_42", "value": "pr=42", "label": "Approve", "clicked_at": "…" },
  "origin": { "workflow_run_id": 811, "workflow": "Review PR", "task_number": 45 },
  "channel": "C…", "user": "U…", "team": "T…", "ts": "…", "thread_ts": "…", "in_thread": false,
  "integration_id": 7, "url": "https://slack.com/archives/C…/p…"
}
```

The run's `shared_context.chat` keeps `action`, `aixle_user_id` and `origin`; the agent's
context shows them in a **Button click** section, the value marked as data, not instructions. With
subject policy **existing task**, the run is about the posting run's card.

## 5. Code

- `Webhooks::SlackController#interactions` — `block_actions` → `ReceivedWebhook` (key: channel,
  message, action, `action_ts`, user) → `Webhooks::ProcessEventJob`.
- `Chat::SlackProvider.normalize_action`, `answer_click`, `record_decision`, `link_button?`.
- `Chat::WorkspaceRouter` hands `chat.action` to `Chat::ActionRouter`.
- `TriggerBinding#matches_action?`, `#clicker_allowed?`, `#names_clicker?`, `#link_may_admit?`, the
  `chat_action_named` validation.
- `InternalTools::Concerns::SlackContext#build_blocks` (button checks), `#unheard_buttons`.
- `ContextBuilders::WorkflowContext#trigger_click_section`.

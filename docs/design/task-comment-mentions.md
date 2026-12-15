# @mentions in task comments

Built.

A task comment can ask a project member or a project team a question with an `@mention`. The
question reaches them in the Inbox, stays open until they answer it, and is readable by workflows
and over MCP, so a status report can list the open questions waiting on each person.

It comes from a client that keeps stakeholder questions as task comments: with no way to point a
comment at a person, the question went to Slack and the answer was copied back by hand.

User-facing description: [user-guide/board.md](../user-guide/board.md#asking-someone-in-a-comment).
Inbox kind: [notifications.md](./notifications.md).

## 1. The token

A mention is written into the comment body as a markdown link with an `@` in front:

```
@[Ana Ruiz](user:12)    a person
@[Design](team:3)       a project team
```

- The stored text reads as a name wherever it is shown raw: to an agent, in the activity feed.
  An Inbox quote shows plain words: `MarkdownPlainText` drops the markup and the mention becomes
  its name. Agents write the same form, with ids from `board_list_members` or the MCP
  `list_project_members` / `list_project_teams`.
- The id is what counts; the label is what the author saw. The UI draws the mention with the
  current name of the person or team.
- The grammar lives twice and changes together: `TaskComments::Mentions::PATTERN` on the server,
  `app/frontend/shared/lib/mentions.ts` in the client.
- A token inside a code block is still a mention. Nobody has needed otherwise.

## 2. The record

`task_comment_mentions`: one row per person or team a comment mentions.

| Column | |
|---|---|
| `task_comment_id` | cascade |
| `user_id` / `project_team_id` | exactly one is set (check constraint); cascade |
| `resolved_at`, `resolved_by_id` | when it was answered, and by whom (nullify); for an agent, its run's person |
| `resolved_by_agent` | the agent's name when an agent marked it answered; shown as "<name> (agent)" |

Rows are written only by `TaskComments::Mentions.sync`, from the body, on every create and edit of
a person's comment (`TaskService`) and of an agent's (`board_add_comment`). System comments (email
triggers, run summaries) are not parsed: their text comes from outside.

`sync` keeps a target only when it is a person who can open the project
(`Project#accessible_user_ids`) or one of the project's own teams; anything else stays plain text.
A person's comment does not mention its author. An agent's comment is written under its run's
person and may ask that person.

## 3. Threads

`task_comments.parent_id` (cascade) makes a comment a reply. Threads are one level deep: the
parent is always the comment that starts the thread, and a reply to a reply is stored under that
comment (`TaskComment` before validation). The parent must be on the same task. A comment that has
replies cannot be deleted (422); it can still be edited. People reply with **Reply** under any
comment of the thread; agents with `reply_to` on `board_add_comment` and `add_board_comment`.
`TaskCommentResource#parent_id` carries the thread to the UI, `board_get_comments` and
`list_board_comments`.

A deeper tree would need no other column, only a parent that is not normalised. It is not built:
the drawer is narrow, and the answer rule below needs a thread, not a tree.

## 4. Open and answered

A mention is a question; it is open until one of:

- **a reply**: the person, or any member of the team, replies in the mention's thread after it
  (`TaskComments::Mentions.answer_by`): the thread's first comment and the replies before it. A
  comment that starts a thread answers nothing, and a reply answers nothing in another thread, so
  one answer does not close unrelated questions to the same person. An agent's comment answers
  nothing, even one written under the person.
- **Mark answered**: the person asked, a member of the team asked, or the comment's author marks
  it (`PATCH /api/v1/projects/:project_id/tasks/:task_id/mentions/:id`). This is for an answer
  given on a call or in Slack, or a question no longer needed. It is a write, so a viewer cannot.
  `answer_mention` (MCP) does the same on the same terms.
- **an agent marks it**: `board_answer_mention`, by the mention's id, for any open question on the
  run's board. It is how an answer copied in from Slack closes the question, since an agent's
  comment answers nothing.

Editing a mention out of a comment deletes its row; deleting the comment deletes them all. Either
takes the Inbox item away (`Notifications.forget`).

## 5. Inbox

Kind `task.mentioned`, "A comment asks you or your team": category **Needs your action**,
actionable, on by default, and it passes a project mute: a question put to you by name is not the
noise a mute is for.

- Recipients: the person, or every member of the team when the item is sent.
- The subject is the mention; resolving the mention resolves the item, which then reads
  "… — answered by <name>".
- The item opens the task on the comment (`#comment-<id>`), and opening the task page marks the
  person's mention items read.
- Whoever a comment mentions does not also get `task.commented` for it.

## 6. Reading the questions

| Where | What |
|---|---|
| `TaskCommentResource#mentions` | each comment's mentions: kind, user or team id, name, `resolved_at`, `resolved_by_name`. Read by the UI, `board_get_comments` and `list_board_comments` |
| `board_list_mentions` (workflow step), `list_mentions` (MCP) | `TaskComments::MentionList`: a board's questions, oldest first, open by default (`state`: `open` / `answered` / `all`), filtered by `user_id` (with that person's teams), `team_id` or `task_number`; archived tasks left out. Each row has `waiting_on`, the task, who asked and when, the text with mentions as names, the comment's `url`, and who answered |

## 7. UI

- The comment field (new and edit) is a CodeMirror editor (`shared/components/MentionEditor`) that
  offers the project's members, the author left out, and teams after `@`, the matched letters
  marked. Arrow keys and Enter pick; Escape closes the list without closing the drawer. The
  document is the stored text: a picked mention is its token, drawn as an `@Name` pill that the
  caret steps over and Backspace removes whole.
- A comment draws each mention as a name, and under the text one line per mention: **Waiting
  on** the name with **Mark answered** for whoever may, or the name and **answered**.
- Threads are listed newest first; a thread's replies sit under its first comment, oldest first,
  on a line under its avatar. **Reply** opens a field at the end of the thread (Escape cancels it).
  The author and tag filters show a thread when any of its comments matches, with the matching
  replies.

## 8. Not done

- A viewer can be mentioned and gets the Inbox item, but can neither comment nor mark it answered;
  the asker closes it.
- A person who answers in a new comment instead of a reply leaves the question open until
  someone marks it answered.
- A reply notifies as any new comment does; there is no "replied to your comment" notice.
- No email or chat message for a mention; the Inbox carries it.

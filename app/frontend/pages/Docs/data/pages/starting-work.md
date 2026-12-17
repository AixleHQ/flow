# Triggers & Gates

Two halves of one question: what starts a run, and what holds one up.

## Triggers

A trigger is attached to a workflow. Add one from the workflow's Triggers
panel, pick its kind, and fill in what that kind needs. Any trigger can be
switched off with **Enabled** without deleting it.

| Kind | Fires when | Worth knowing |
| --- | --- | --- |
| **Task enters column** | A card lands in the chosen column | The mode decides whether it runs on its own (**Auto**) or offers a button (**Manual**) |
| **On schedule** | A cron expression matches, in the timezone you pick | Use it for recurring work with no card behind it — a nightly report, a weekly sweep. Tick **Skip while the last run is still going** so a run that takes longer than the gap is not joined by the next one |
| **Chat message** | Someone addresses the Flow app in Slack or Microsoft Teams and the message matches your text pattern | Optionally limited to one channel or to direct messages; a cooldown stops a busy channel from starting a run per message. The thread gets a status card that follows the run |
| **Incoming webhook** | An external system posts to the trigger's request URL | The workflow becomes a start API for anything that can send an HTTP request |
| **Task tracker event** | An issue in a connected tracker is created, moves to a status, is assigned, or gets a comment | Needs a tracker attached — until then the type is greyed out and says where to add one; **Connect a board column** on the Trackers page sets one up for you |
| **Pull request** | Someone submits a review on, or comments on, a pull request of a connected repository | Needs a repository on GitHub, GitLab, Bitbucket or Azure DevOps — until then the type is greyed out and says where to add one; filter on the verdict to act on requested changes ([Pull request events](/docs/triggers-and-gates#pull-request-events)) |
| **Email** | An email reaches the address Flow gives the trigger | Choose who may send; each email thread gets one card, and the agent can answer in the thread. Greyed out until the installation receives email ([Email triggers](/docs/email-triggers)) |

Triggers that create a card as they fire let you template its title and give
the run a subject, so the board does not fill up with rows called *Run 41*.

A workflow can also start by hand — **Run** on a card or on the workflow — and
that needs no trigger at all.

> tip Manual mode on a column trigger is the safest way to introduce
> automation: the process is bound and visible, but a person still decides when
> a card is ready for it.

### Who a run belongs to

Every run belongs to a person and uses *their* agent credential. A card's run
belongs to its assignee when they have a connected agent, else to whoever moved
the card or pressed **Run** on it. A run from a schedule, a chat
message, a webhook, a tracker or an email belongs to whoever created the trigger, because
nobody is at the keyboard when it fires — so the creator needs a connected
credential for every runtime the workflow uses. The project owner or a company
admin can point such a trigger at another member under **Runs as**.

A card can also be assigned to a [team](/docs/project-teams),
and a trigger can run as one. Then each run goes to one member of the team,
picked by its strategy from those whose agents can take it, and belongs to
that member from then on. When no member can take it, the run fails at once
and says why for each of them.

The session also acts as that person: the agent's board comments, attachments,
moves and gates, and its tracker uploads, are recorded under their name.

## Gates

A **gate** is a check a card waits on before work moves on. Most gates wait for
CI. A review gate waits for a member's verdict on a [page](/docs/pages).

The card shows its newest CI gate as a badge (**CI pending**, **CI passed**,
**CI failed** or **CI stale**) and a waiting review as **Review**. In the
task's sidebar, each CI gate under **CI Gates** has a compact chip:

| Chip | Meaning |
| --- | --- |
| **waiting** | The check is still running. The chip pulses like a live run |
| **passed** | The check reported success |
| **failed** | The check reported failure — a verdict, so fix the code |
| **stale** | No verdict ever arrived. Something never reported; a tooltip explains why and offers to clear the gate |

**failed** and **stale** need different reactions, which is why they do not
share a colour. A failure means the work is wrong; a stale gate means you do
not know yet, and should look at why CI went quiet.

A gate can also name the column its task goes to when it passes or fails
(`on_pass` and `on_fail`). Without one, the column's workflow runs again. See
[Where the task goes next](/docs/triggers-and-gates#where-the-task-goes-next).

A collapsed column keeps this visible: a card that is gated shows as waiting
rather than as its running run, so a blocked card cannot hide behind a busy
one.

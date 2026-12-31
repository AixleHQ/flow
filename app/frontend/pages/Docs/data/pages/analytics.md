# Analytics & Cost

Agent work costs money per run, so Flow counts it everywhere: per card, per
project, per company.

## Project analytics

The project's **Analytics** page answers "what did this cost us, and where did
it go?"

- **Period** — the last 7, 30 or 90 days, the last year, or a custom range of
  days (say, the last two weeks); every panel follows it.
- **Scope** — switch between all sessions and workflow-driven ones, so ad-hoc
  experiments do not muddy the numbers for an automated process.
- **Participant** — narrow to one person's work.
- **Cost & token usage** — spend and tokens over the period.
- **Agent activity** — sessions and cost per runtime, so you can see what your
  Claude Code and Codex usage actually cost side by side.
- **Workflow breakdown** — per workflow, which is how you find the process that
  is quietly expensive.
- **Contribution heatmap** — activity over time at a glance.

## Company analytics

Admins get the same questions asked across every project: a per-project
breakdown, and a **sources** panel showing where sessions came from — the
board, a schedule, Slack, a webhook, a person — each as a share of the total.
A project [hidden from admins](/docs/people-and-access#who-sees-a-project)
still counts, as **Private project · <owner>**.

### Waiting for workers

On flow.aixle.com the page also shows how long sessions waited because every
[worker](/docs/session-queues) of the company was busy: how many waited, the time they waited
added up, a typical wait, and the wait that 1 in 20 of them went over. Charts show on which days
and at which hours of the day that time piles up, and a table splits it by project. Use it to
decide whether the company needs more workers, and to show others why.

- Only waits that more workers would have shortened count. A session held back by its own
  project's **Max at once**, or by workers guaranteed to other projects, is not here.
- A wait belongs to the day and hour the session joined the queue, in your time zone. The current
  hour is added after it ends.
- The section is there only when some session in the period waited 5 minutes or more. It covers the
  whole company, so **My activity** does not have it.

Large numbers are abbreviated (thousands of tokens, thousands of dollars) so a
row stays readable.

## Where else cost shows up

- On a **card**, in its Analytics tab — what this one piece of work cost.
- On a **run**, in the header totals and per step.
- In your **Profile → Usage** — your own consumption, and the time left on any
  usage window that applies to you.

> tip Two numbers explain most surprises: cost per session on
> [Overview](/docs/project-home), and the workflow breakdown here. A workflow
> with a retry loop shows up in the second long before anyone notices in the
> first.

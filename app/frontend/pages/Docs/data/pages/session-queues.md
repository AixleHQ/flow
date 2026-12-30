# Session queues

Only so many agent sessions can run at once: each of your company's
**workers** runs one. When more are asked for than there are free workers, Flow
**queues** them rather than failing them: a queued session keeps its place,
starts by itself when a worker frees, and never loses the work that was asked of
it.

This page covers how the workers are shared between your projects, how to make
sure the projects that matter most never wait, and what a waiting session is
waiting for.

## What is queued, and what is not

**Queued:** every session. Workflow-step sessions and agent sessions started
inside a project wait in that project's queue.

**Agent logins** have no project, so they queue per person instead: two at a
time, outside the company's workers. Signing in to two runtimes at once starts
both immediately.

**Not queued:** tool executions. Running a tool on its own is not a session and
takes no worker.

## The numbers

| | set by | what it means |
|---|---|---|
| **Workers** | an owner, on **Settings → General** | how many sessions all of the company's projects may run at once |
| **Priority** | an administrator, on the company's **Workers** page | which project gets a shared worker first: High, Normal or Low |
| **Guaranteed workers** | an administrator, on the company's **Workers** page | how many of those workers are kept for this one project |
| **Max at once** | an administrator, on the company's **Workers** page | the most this project runs at once |

A project's settings show its three. A project can have a guarantee, a maximum,
both or neither. This is how it works on flow.aixle.com. An AWS Marketplace installation has one number per
project instead, described [below](#aws-marketplace-reserved-workers), and a
self-hosted one has [no worker limits](#self-hosted-no-worker-limits).

### Projects with nothing set

They share every worker no project is guaranteed, and take turns on them by
priority ([below](#prioritising-projects)). Each of them can use every worker the
company has.

### Guaranteed workers

They are kept for the project. It can always run that many sessions, because
nothing else may occupy them, even while the project sits idle.

Above its guarantee the project shares the other workers like any project, up to
its maximum. A project guaranteed 2 can run 5 at once while the shared workers
are free, and still has its 2 when they are not.

### Max at once

The most the project runs at once, even when workers are free. It takes nothing
from the other projects: it only stops this one from filling the company. Left
empty, the project can use every worker the company has (in a company with no
worker limit, the default, [below](#a-company-with-no-worker-limit)).

### Numbers set before the two were separate

A project's number from before became both: guaranteed workers and its maximum,
the same value, so it works as it did. The **Workers** page says so. If the
project only needed to run more at once, clear **Guaranteed workers** and keep
the maximum.

### A company with no worker limit

A company with no worker limit (an organisation **Managed by Aixle**, for one)
is never short of workers, so its projects never wait for each other. On its
**Workers** page **Priority** and **Guaranteed workers** are greyed out, because
they only decide who gets a worker the company is short of. Each project runs up
to its **Max at once**; a project with none runs at most **4** (the deployment
can change that default). A guarantee set earlier is kept for when the company
gets a limit, and lowering the maximum below it lowers it too.

### AWS Marketplace: reserved workers

An AWS Marketplace installation has one number per project,
**Reserved workers**. It is both a guarantee and the project's maximum: a
project with 3 reserved can always run 3 and runs 3 at most, even when the
shared workers are free. **Clearing the field** gives the reservation back.

A project with no reservation runs at most **4** sessions at once, however many
workers the company has (the deployment can change that default). A company
whose work all sits in one project should reserve workers for it, or the rest
can never be used.

### Self-hosted: no worker limits

A self-hosted installation sells no workers, so it has no limits and its settings
show no worker numbers: every session starts as soon as it is asked for, and
only the cluster or the runner machines bound how many run at once. An operator
who wants a bound sets `SESSION_PROJECT_CONCURRENCY_DEFAULT`, the most any
project runs at once, or gives a company a limit in the admin.

## Prioritising projects

On flow.aixle.com two settings decide who goes first.

**Priority** decides which project gets a shared worker when several wait. It
costs nothing: an idle High project holds nothing back. A shared worker that
frees up goes to the project

1. where a person is waiting: its next session is an agent session someone
   opened;
2. whose next session has waited more than an hour, whatever its priority (the
   longest wait first);
3. of the highest priority;
4. whose next session has waited longest.

So a Low project is never held back for long. When workers are short for hours,
every project has waited that long, the order becomes longest wait first, and
that is the time to add workers.

**Guaranteed workers** are for the projects that must never wait at all. Ten
workers across eight projects, two of which must never wait:

```
workers                     10
  guaranteed SDLC         4   ← SDLC can always run 4
             Support      2   ← Support can always run 2
  shared                  4   ← every project shares these
```

SDLC and Support never wait behind Marketing, and a busy week in Marketing never
slows them down. Marketing, Operations, Accounting and the other projects take
turns on the shared 4, longest-waiting session first. When SDLC has more work
than its 4, it takes its turn on the shared 4 too.

What this costs you:

- **A guaranteed worker sits idle when its project does.** Nobody else may
  borrow it, and you pay for it either way.
- **Outside the hosted product, a reserved project cannot burst.** In the
  example, SDLC would run 4 at most, even when nobody is using the shared 4.

Outside the hosted product Flow does not rank projects: the shared workers are
first come, first served, and guarantees (reserved workers) are the only way to
put one project first.

### Inside a project

On flow.aixle.com the session a project starts next, when it gets a worker, is

1. one a person opened and is waiting on;
2. one someone moved with **Move to top** on the **Workers** page, the latest
   move first;
3. one that has waited more than an hour, the longest wait first;
4. the next in the project's **Queue order**, set in the project's settings:

| Queue order | Next session |
|---|---|
| **Oldest work first** | the one whose board task was created first; a run with no task counts from when the run started |
| **Furthest along first** | the one whose task sits furthest along the project's columns (its boards in the order they were made, each board's columns left to right), then highest in its column; runs with no task go after every task, the oldest first |
| **Task priority first** | the one whose task has the highest priority (Critical, High, Medium, Low; a task with none counts as Medium), then the oldest work |
| **Order of arrival** | the one that asked for a worker first |

A new project starts with Oldest work first. A project created before the
setting existed keeps Order of arrival until someone changes it.

Changing the order puts the sessions already waiting in the new order at once.
So does moving a waiting session's task on the board, or changing its
priority, when the order depends on it. Move to top only reorders the project's
own queue: the session does not pass another project's sessions.

Outside the hosted product a project's sessions start in the order they were
asked for, and there is no queue order to set.

## The budget rule

Guarantees come out of the company's workers, so together they can never
exceed it. Saving a number that does not fit is refused, and the message says
what is left:

> 5 exceeds the company's 10 workers. 7 of 10 is already guaranteed to other
> projects, so this project can be set to at most 3.

A project's settings and the company's settings both show how many workers are
guaranteed to no project, and which projects hold the rest.

**Max at once** takes none of the budget, and neither does a project with
nothing set. Every project can have a maximum, whatever the others are
guaranteed. Outside the hosted product the same rule applies to reservations.

### When the guarantees no longer fit

The company's workers can drop below what its projects are guaranteed: an
owner lowers the number, or the company falls back to the free trial's
one worker. Flow then keeps **no** guarantee until they fit again. Every project
shares the company's workers, by priority as above, each up to its own
maximum. The company's settings and each project's settings say so.

Nothing you set is changed. Once the workers cover the guarantees again, or the
guarantees are lowered to fit, each project has its guaranteed workers back.
Outside the hosted product the same happens to reservations, and a project's
reserved number only caps it until they fit.

## Who can change what

- **The number of workers:** an owner, on **Settings → General**. The
  free trial runs one worker, and the number can be changed once a card is
  added.
- **A project's priority, guaranteed workers and maximum:** an administrator,
  on the company's **Workers** page. During the free trial only the priority.
- **A project's queue order:** anyone who can edit the project, in its settings.
- **Move to top:** anyone who can edit the session's project, on the **Workers**
  page, on any waiting session but the one its project starts next.
- **A project's reserved workers** outside the hosted product: an administrator,
  in that project's settings. Not during the free trial.
- **A platform admin** can change either in the admin area.

Everyone else sees the numbers but cannot change them.

## What a waiting session looks like

A session that is not running yet tells you which of these it is waiting for:

| Shown | Meaning |
|---|---|
| **Waiting for a free session slot** | Every worker the project may use is busy. Another session has to finish first. |
| **Waiting for cluster capacity** | A worker was granted, but the cluster has nowhere to put the container yet. |
| **Waiting for a free machine** | The project runs on its own [runner](/docs/runners), and every machine of it is busy. |
| **Starting session…** | A worker is granted and the container is coming up. |

On flow.aixle.com a worker that frees up goes to the project whose turn it is
([Prioritising projects](#prioritising-projects)). Outside the hosted product,
sessions start in the order they were asked for, across all of a company's
projects: a worker that frees up goes to the session that has waited longest,
unless that session's own project is at its limit. Cancelling a queued session
gives its place to the next one immediately.

### On flow.aixle.com: why, and where in line

On flow.aixle.com a session waiting for a free slot says why, and gives its
place in the company's line ("3rd in line"). The run page and the task's card on
the board say the same.

| Shown | Meaning |
|---|---|
| **All 4 of your workers are busy** | Every worker the company has runs a session. |
| **This project runs at most 2 at once** | The project is at its **Max at once**; other projects may still start. |
| **The free workers are guaranteed to other projects** | Workers are idle, but they are kept for projects with guaranteed workers. |

**Workers**, in the company sidebar under Monitoring, shows the whole picture to
every member of the company: each project's priority, guaranteed workers and
maximum, what is waiting in the order it will start, and what each busy worker
runs. An administrator edits the projects' numbers in the table and saves them
together with **Save changes**; if one of them is refused, none is saved.
A project [hidden from them](/docs/people-and-access#who-sees-a-project) is in
the table as **Private project · <owner>**, so its numbers can still be set. A
session a person opened is marked **A person is waiting**. Every session names
the person it belongs to. One of a project you cannot open shows as "Another
project" and that name, so you know whom to ask, with nothing about its work.
Someone who can edit a project can move one of its waiting
sessions to the top of the project's queue. Changes apply to sessions that
start after them: a running session keeps its worker. While sessions wait, the **Projects** page
says how many and for how long, and marks the projects they wait in.

An interactive session keeps its worker while it waits for its person. **Suspend**
beside it on the Workers page gives the worker back without losing the work: you
can suspend your own sessions, and an admin or owner of the company can suspend
anyone's, a hidden project's included. Its person gets a message and
[restores it](/docs/sessions-and-runs#suspending-and-restoring-a-session) when they are back.

For a session you may suspend, the page says when its person was last active in its
terminal, or that they closed it. Work in the session's IDE does not show there, so
ask before you suspend a session that looks quiet.

When sessions have waited 15 minutes and an interactive session has held a worker at
least as long, the company's admins and owners get an [Inbox](/docs/notifications) item that says how
many wait and whose interactive sessions hold the workers. It closes by itself once the
queue moves on. A queue behind automatic sessions alone sends nothing.

### On flow.aixle.com: when to add workers

Once sessions have waited 5 minutes because every worker of the company is
busy, the **Workers** page, the **Projects** page and the waiting session's own
page suggest adding workers:

| Who reads it | Where it leads |
|---|---|
| An owner paying by card | **Settings → General**, to the **Workers** field |
| An owner on the free trial | **Billing**, to add a card |
| An owner paying through AWS Marketplace | the listing, where the subscription is changed |
| Anyone else, admins included | nowhere: it asks them to ask an owner |

It never appears while a project waits at its own maximum, or while the free
workers are guaranteed to other projects: raising the maximum or reviewing the
guarantees costs nothing. Nor does it appear for a company Aixle runs for you.
Closed with its **Hide for 7 days** button, it stays hidden from you in that
browser for 7 days.

These pages show the queue as it is now. For the waits of the last weeks or
months, an administrator opens [Company analytics](/docs/analytics#waiting-for-workers):
**Waiting for workers** adds them up by day, hour of the day and project.

## Things worth knowing

- **Lowering a number never stops a running session.** It only stops new ones
  from starting until usage falls below it.
- **Raising a number takes effect at once.** Whatever was waiting starts
  immediately; there is nothing to restart and nothing to wait for.
- **Queue time is not run time.** A session that waited an hour for a worker
  does not lose an hour of its own execution budget.
- **A queued step does not make its run look stuck.** A run whose step is
  waiting for a worker reports itself as queued rather than running, and is
  never reaped for being slow.

## For operators

A company's workers are its limit, held in the database. Its owners set
it on **Settings → General**, and a platform admin on the company's page in the
admin. A company with no limit of its own is unbounded: each project still runs
at most the default, a project's guarantee holds nothing back, and nothing is
metered. Where we host, a paying company cannot be left without a
limit; an internal organisation is left unbilled by ticking **Managed by
Aixle**, which also takes the limit out of its own owners' hands.

There is no deployment-wide ceiling. `SESSION_CONCURRENCY_LIMIT` used to be one
and nothing reads it any more: a single number for the whole installation could
not describe a deployment running several organisations, and it was never the
number a customer was sold.

Lowering a company below the sum of its projects' guarantees is possible, and
nothing refuses it — a downgrade must not be blocked by how the capacity was
divided. The guarantees are then paused, as described above: the company limit
is honoured and every project shares it. The queue health line logs the
state and raises no alert.

Admission is always on and cannot be paused.

The per-project default is `SESSION_PROJECT_CONCURRENCY_DEFAULT`, read live — a
config change applies as each pod restarts, with nothing to run afterwards.
Where we host it applies only to a company with no limit; otherwise a project
with no maximum of its own may use all of its company's workers. Unset, it is 4,
except in a self-hosted installation, where a project then has no limit.

Where we host, a session counts as waiting too long after 60 minutes, when it
goes ahead of projects of higher priority and of its own project's queue order.
`SESSION_MAX_WAIT_MINUTES` changes that, read as each pod starts. The suggestion
to add workers appears after 5 minutes; `SESSION_ADD_WORKERS_PROMPT_MINUTES`
changes that.

A project row from before guarantees and maxima were separate keeps its number
as both, marked `set_before_split` for a review with the customer; the mark goes
when either number is changed.

The admin's Session admission page shows the current queues, each project's
guarantee and maximum, and the health counters.

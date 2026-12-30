# Team & Access

Membership has two levels, and they answer different questions: *who belongs to
the company* and *who works on this project*. Inside a project,
[teams](/docs/project-teams) group its members so that runs are shared out
between their agent subscriptions.

## Roles

| Role | Can |
| --- | --- |
| **Owner** | Everything an admin can, plus billing, the number of workers, how people sign in (sign-in methods, your own identity provider, directory sync, the domain and joining by domain), and who else is an owner |
| **Admin** | Everything an employee can, plus members, integrations, settings, and the company-wide analytics, sessions, and assets. An admin opens every project but those [hidden from admins](#who-sees-a-project) |
| **Employee** | Work inside the projects they are on: the board and its cards, workflows, runs, resources |
| **Viewer** | Read. Boards, runs and results are visible; nothing is started or changed |

A role is per company. Being a viewer in one workspace and an employee in
another is normal, and onboarding adapts: a viewer is never asked to connect an
agent.

### Owners

Whoever creates a workspace is its first owner. Only an owner makes someone else
an owner, or makes an owner an admin again; an admin can neither change an
owner's role nor suspend or remove one. A workspace always keeps one active
owner, so the last one cannot leave, step down, be suspended or removed, be
deleted, or be switched off by directory sync — make someone else an owner
first.

This keeps the bill with the people who pay it: a consultant or partner you make
an admin can build and run everything, but cannot add workers or change who pays.

## Getting people in

There are two ways, and only one of them works out of the box.

**By invitation.** An admin invites an address from **Members → Invite**. The
person gets a link, accepts, and joins with the role they were given. This always
works, needs nothing set up, and is the only way in until the step below is done.
Until they accept, the invitation stays on the Members page as **Pending**. The
link works for 7 days, after which the row reads **Expired**. **Resend** on the row
mails a fresh link, and the old one stops working.

**By email domain.** Anyone signing in with an address at the workspace's domain
joins without an invitation — useful once a team is more than a handful of people.
An owner switches it on with **Accept new people automatically** on Settings →
Access, and it does nothing until the domain is **verified**.

### Verifying your domain

Creating a workspace proves that somebody receives mail at one address. Letting
everyone from the domain in is a claim on the whole domain, so it waits for a
record only the domain's owner can publish:

```
Name:   _aixle-challenge.yourcompany.com
Value:  aixle-domain-verification=<the token shown on Settings → Access>
```

Publish it in your DNS, then press **Check now**. DNS usually takes a few minutes
to spread, so "we could not find that record yet" means *not yet* rather than
*wrong*.

Until it is verified, nothing else about the workspace changes — invitations work
exactly as before, and the automatic-joining switch simply has no effect.

> info Verifying decides who gets **in**, not who owns the domain: a domain
> already taken by another workspace cannot be claimed again either way.

## Company members

**Members** under the company lists everyone in the workspace, searchable by
name. An admin can promote an employee to admin from the row menu; an owner can
also make a member an owner, or an owner an admin again.

**Projects & teams** shows the projects each person owns or is a member of, and
the teams they are in there; a team they are paused in is marked. Admins and
owners also open projects through their role, which the column says in one line;
of those projects it lists only the ones where they are in a team. You see only
projects you can open yourself, and archived ones are left out.

## Project members

A project's **Members** page controls who is on this project. **Add
Collaborator** opens a picker listing only company users who are not already
here, so you cannot add someone twice. A private project takes no members (see
[Who sees a project](#who-sees-a-project)). The project owner is badged and cannot
be removed; removing anyone else asks first.

Members are matched by name *and* email when you search, which is the quicker
route in a company where several people share a first name.

> info Adding someone to a project does not give them a credential. They still
> connect their own agent in [Profile](/docs/getting-started) before they can
> run anything.

## Who sees a project

A project's owner and its members always see it. Who else does is the project's
**visibility**, picked in **Create New Project** and changed later under the
project's **Settings → Visibility**:

| Visibility | Who else sees the project |
| --- | --- |
| **Company admins** (the default) | The company's admins and owners |
| **Company owners** | The company's owners; admins don't |
| **Only me** | Nobody: not the company's admins, not its owners. A private project has no members |

Only the project's owner changes it. A project with members becomes private
only once they are removed.

Making a project less visible takes it away from the people it now shuts out:
they leave its teams, a trigger that ran as one of them runs as the project's
owner, and their runs and sessions in it are stopped.

Elsewhere in the company a hidden project never shows its name. On **Workers**,
in company **Analytics** and on the company's **Pages** list it reads
**Private project · <owner>**; company **Sessions** leave it out. A session of it that
holds or waits for a worker shows on **Workers** as "Another project" with the name of
the person it belongs to, and an admin can suspend it there. A template published from it is seen by the
whole company: publishing is the person's own choice. The owners' **Workers** table still sets its priority and maximum,
so a sandbox cannot take every worker.

When the owner of a private project leaves the company, nobody inherits it: the
project stays theirs, unseen, and its triggers are switched off. Invited back,
they find it as they left it, triggers still off. If their account is deleted,
the private project is deleted with it. A project that is only hidden from
admins goes to another company owner, the one who has been an owner longest.
Nobody chooses who takes it, and the remove and leave dialogs do not list it.
While the company has no other owner it stays with the person who left, like a
private one: unseen, its triggers off.

> info The project's name stays unique in the company, so creating a project
> under a name a hidden project uses is refused as a taken name.

## Project teams

A project's members can be grouped into **teams**: a card can be assigned to a
team and a trigger can run as one, and each run goes to whichever member the
team's strategy picks, on that member's own agent subscription. Teams have
their own page: [Project teams](/docs/project-teams).

# Getting Started

From an invitation to your first running workflow.

## Sign in

Accept the invitation you were emailed, or sign in if an account already exists
for you. Flow takes a password, an emailed sign-in link, a passkey, Google,
Microsoft, or your company's own single sign-on — whichever your installation
and your workspace allow. See [Signing in & SSO](/docs/signing-in).

## Onboarding

First-run onboarding is two steps and takes a minute.

**1. About you.** Pick the role card that matches how you will work, and choose
the language you want agents to write in — task summaries, review notes, and
generated documents follow it. Continue stays disabled until both are set.

**2. Connect agents.** One card per supported runtime: Claude Code, Cursor
CLI, Codex, Gemini CLI, Antigravity CLI, Grok, Kiro CLI, GitHub Copilot CLI and OpenCode. Click **Connect**
on the one whose
account you already have. A terminal opens inline, the runtime's own login runs
in it, and Flow keeps the resulting credential for you.
[Connecting an agent](/docs/connecting-agents) has the steps for each one.

Nothing can run on your behalf until you connect at least one agent.

> info Want to look around first? Choose **Skip for now** and confirm. You can
> browse projects and boards — and, as an admin, invite members and manage the
> company — right away. Workflows, sessions and the Builder stay blocked with
> "No agent credentials" until you connect an agent in **Profile**.

> info Invited as a **viewer**? The connect step is replaced by a short tour.
> Viewers read boards, runs and results; they do not start work, so they do not
> need a credential.

## Getting started and the product tour

Where your installation has the product tour switched on, onboarding ends on a
**Getting started** page instead of the project list. Its cards connect an
agent, open the template catalog, start AI Builder or set up Personal MCP, and
start the **product tour**. In about five minutes it sets up a small assistant:
you install the *Hello Flow* starter template into a new project, switch on its
trigger and put a company's name on the board, and two agents research the
company and make a one-page profile. While they work, the tour shows where each
part of the project lives, and the tools you can bring for your own processes;
when they finish, it opens the one-pager on the card. A viewer gets a shorter
tour of projects, the board and Sessions & Runs, with nothing to run.

You land on Getting started after each sign-in until you finish or skip your
tour. Start it again at any time from **Start product tour** in the user menu.

## Your profile

Everything personal lives in **Profile**, on five tabs.

| Tab | What is there |
| --- | --- |
| **Account** | Your display name, your connected agent credentials and the order they run in, default models, the companies you belong to, and the [teams](/docs/project-teams) you are in — with **Leave**, and a switch that keeps you out of teams altogether |
| **Usage** | Your own sessions, tokens and spend — plus any usage window that applies to you, with the time left on it |
| **MCP** | Personal access: generate a token so an agent you run *outside* Flow (your own Claude Code, for example) can reach your Aixle projects |
| **Security** | Your sign-in methods, passkeys, authentication codes, and the devices you are signed in on |
| **Connected accounts** | Your own GitHub, GitLab and Bitbucket accounts, so agents can push and open pull requests as you — with a per-project switch for your tasks and for other people's — and your Google Workspace account, so agents can read your mail, calendar and meetings in your own tasks |

Credentials expire the way the underlying product's do. Reconnect from the same
place — the Account tab — and runs pick the new credential up.

**The order your agents run in.** Under **Agent Runtimes**, your connected agents
are listed in the order a workflow step that pins no runtime tries them. The step
starts on the first one that can run: an agent whose login has expired, or whose
quota is used up, is passed over for the next, and the card says which agent starts
your next step and why another is passed over. When a step stops in the middle
because its agent's quota ran out or its login failed, it runs again on the next
agent in your order that can run, on that agent's default model, without using up
one of its retries; the run does not go back to an agent it stopped on. Drag an agent
to move it (on a phone, press and hold it first), or focus its handle and use the
keyboard. An agent you connect for the first time joins the end; one you
disconnect and connect again keeps its place. Steps that pin a runtime, and runs you
start with a runtime picked, are not affected: they run on that runtime only.

## Open your first project

Go to **Projects**, pick one, and you land on its **Overview**: recent
activity, how tasks are spread across the board, runs, sessions, success rate,
and spend. From there, **Boards** opens the board where work actually happens,
and **Tasks** lists every task of the project.

## What to read next

1. [Tasks & the board](/docs/tasks) — where work enters and results land
2. [Building workflows](/docs/running-workflows) — turning a process into sessions and steps
3. [Sessions & Runs](/docs/sessions-and-runs) — watching and steering a run

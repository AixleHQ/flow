# Aixle Flow

**The team-level control plane for AI coding agents.**
Put a card on the board, an agent picks it up in an isolated container,
your team sees the run, the cost, and the output — without anyone
opening a terminal.

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)
[![Built with Rails](https://img.shields.io/badge/built%20with-Rails-cc0000)](https://rubyonrails.org/)
[![React 19](https://img.shields.io/badge/react-19-61dafb)](https://react.dev/)
[![Release](https://img.shields.io/github/v/release/AixleHQ/flow)](https://github.com/AixleHQ/flow/releases)

[![CI](https://github.com/AixleHQ/flow/actions/workflows/ci.yml/badge.svg?branch=develop)](https://github.com/AixleHQ/flow/actions/workflows/ci.yml?query=branch%3Adevelop)
[![Backend coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FAixleHQ%2Fflow%2Fbadges%2Fbackend-coverage.json)](https://github.com/AixleHQ/flow/actions/workflows/ci.yml?query=branch%3Adevelop)
[![Frontend coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FAixleHQ%2Fflow%2Fbadges%2Ffrontend-coverage.json)](https://github.com/AixleHQ/flow/actions/workflows/ci.yml?query=branch%3Adevelop)
[![Go coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FAixleHQ%2Fflow%2Fbadges%2Fgo-coverage.json)](https://github.com/AixleHQ/flow/actions/workflows/ci.yml?query=branch%3Adevelop)

![Aixle Flow — a card is dragged into an automated column; the bound workflow runs Plan, Implement, Run tests and Open PR across Claude Code, Codex and Cursor CLI, each in its own container, and the sessions table shows the tokens and cost each step spent](docs/assets/demo.gif)

## Why Aixle Flow

Cursor and Claude Code are personal superpowers. They run on **your**
laptop, in **your** terminal, for **your** task. Once more than one
person on a team starts delegating work to agents, the wheels come off:

- Nobody knows what's running, where, or whether it's stuck.
- There's no shared trail of what an agent did or how much it cost.
- Setup is per-developer, so the team uses agents five different ways.

Aixle Flow is the layer above the agent — the Kanban board, the workflow
graph, the audit log, the cost meter. The agent stays great at coding;
Aixle Flow makes it usable by a team.

It is the only open platform we know of that combines:

- A **board** with column → workflow bindings (drop a card, trigger a run)
- A **DAG workflow engine** with retries, approval gates, and parallel steps
- **Container-isolated** agent execution (Claude Code, Cursor CLI, Codex, Antigravity CLI, Grok CLI, Kiro CLI, Copilot CLI, OpenCode)
- **MCP-native** tool integration
- **Per-session cost tracking** in tokens and cents
- **Temporal** under the hood for durable, long-running runs

## Quickstart

Three commands to a working app on `http://localhost:4000`.

```bash
git clone https://github.com/AixleHQ/flow.git && cd flow
cp .env.example .env.development   # fill in OAuth secrets if you want SSO
make setup                          # builds containers, installs deps, seeds DB, pulls agent images
```

Then start everything in one terminal:

```bash
make up       # web, worker, db, redis, traefik, temporal
```

Open `http://localhost:4000` and sign in as `admin@example.com` with the
`ADMIN_PASSWORD` from `.env.development` (`make setup` generates it).

The first `make setup` builds the web image and downloads the agent images, so it takes
about ten minutes; later starts take seconds.

Need more detail? See [docs/quickstart.md](docs/quickstart.md).

## Documentation

Three tiers, each independently navigable:

| Tier         | For                            | Where                                       |
| ------------ | ------------------------------ | ------------------------------------------- |
| **Quickstart** | First-time users, ~10 min    | [docs/quickstart.md](docs/quickstart.md)    |
| **User Guide** | Common workflows & gotchas   | [docs/user-guide/](docs/user-guide/index.md) |
| **Reference**  | Full API / CLI / config surface | [docs/reference/](docs/reference/index.md) |

## Running it in production

`make setup` starts a development stack. A production deployment is yours to put
together from the same parts:

- **Images.** Every release publishes the app image (`flow-web`) and the agent images to
  `ghcr.io/aixlehq` under its version; [releasing](docs/operations/releasing.md) lists them.
- **Services.** The web image runs as the web server and as the Temporal worker. They
  need PostgreSQL, Redis, a Temporal server and S3-compatible storage.
- **Agent sessions.** On one host, sessions run as Docker containers through the Docker
  socket. A deployment that serves several companies sets `CONTAINER_RUNTIME=kubernetes`,
  which gives each project its own namespace.
- **Configuration.** An installation is self-hosted unless `DEPLOYMENT_MODE` says
  otherwise: no billing, no worker limits, no terms to accept.
  [`.env.example`](.env.example) and the
  [configuration reference](docs/reference/configuration.md) cover every variable.

The hosted version runs on Kubernetes, and its manifests are not in this repository. A
coding agent with this repository open will get a setup together quickly; ask in
[Discussions](https://github.com/AixleHQ/flow/discussions) if you get stuck.

[gfi]: https://github.com/AixleHQ/flow/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22

## Tech Stack

- **Backend** — Ruby on Rails 8, PostgreSQL, Redis, Temporal
- **Frontend** — React 19, Inertia.js, Mantine 9, Vite, TypeScript
- **Agents** — Claude Code, Cursor CLI, OpenAI Codex CLI, Antigravity CLI,
  xAI Grok CLI, Kiro CLI, GitHub Copilot CLI, OpenCode (each runs in its own container — Docker locally, Kubernetes in
  production)
- **Protocols** — MCP for tools, ActionCable for live updates
- **Dev environment** — Docker Compose, one Makefile

## Inspired by

Aixle Flow stands on the shoulders of the open agent-and-workflow
ecosystem. A few projects shaped how we think:

- **[n8n](https://n8n.io)** — workflow automation can be open,
  code-friendly, and priced per run rather than per step.
- **[Dify](https://dify.ai)** and **[Langflow](https://www.langflow.org)**
  — visual, open-source orchestration of LLM agents and pipelines.
- **[Paperclip](https://paperclip.ing)** — treating a roster of agents like an org, with budgets,
  governance, and per-agent cost as first-class concerns.
- **[Cursor](https://www.cursor.com)** — background agents that run in
  isolation and are triggered by events, not just a human at a keyboard.
- **[Temporal](https://temporal.io)** — durable execution as the right
  foundation for long-running, retryable agent runs.
- **[Model Context Protocol](https://modelcontextprotocol.io)** — an open
  standard for giving agents tools.
- The **[Kanban board](https://en.wikipedia.org/wiki/Kanban_board)** — work
  lives in columns anyone on the team can move.

Where each inspired a category, Aixle Flow's own contribution is to make it
**board-native and team-first**: drop a card, an agent runs in a container,
and the whole team sees the run, the trail, and the cost.

## Contributing

We welcome PRs, issues, and discussion.

1. Read [CONTRIBUTING.md](CONTRIBUTING.md).
2. Pick up a [`good first issue`][gfi] or open a
   [discussion](https://github.com/AixleHQ/flow/discussions) before starting on
   something larger.
3. Run `docker compose exec -T web make check_all` before opening a PR.

## License

Aixle Flow is released under the [Apache License 2.0](LICENSE) — a permissive
license that lets you use, modify, self-host, and commercially deploy it freely,
including in closed-source products, as long as you preserve the license and
attribution notices.

See [`LICENSE`](LICENSE) for the full terms, [`NOTICE`](NOTICE) for attribution,
and [`THIRD-PARTY-LICENSES.md`](THIRD-PARTY-LICENSES.md) for the licenses of
bundled dependencies. "Aixle" and "Aixle Flow" are trademarks — see
[`TRADEMARK.md`](TRADEMARK.md).

Contributions are accepted under the Apache 2.0 license and require both a
Developer Certificate of Origin (DCO) sign-off and a signed Contributor License
Agreement (CLA) — see [`CONTRIBUTING.md`](CONTRIBUTING.md).

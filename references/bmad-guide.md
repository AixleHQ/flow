# BMAD Method 7.2.1 — Guide for Designing Workflow Steps

> Pinned to `BmadMethodInjector::BMAD_METHOD_VERSION`; `test/references/bmad_guide_test.rb` fails when the
> pin moves, so this guide is re-checked on every BMAD upgrade.

Verified against the `bmad-method@7.2.1` npm tarball (the installer: a thin wrapper over the skills CLI) and the `v7.2.1` tag of `bmad-code-org/BMAD-METHOD` (`skills/`, `docs/`, `CHANGELOG.md`). Flow installs with `npx -y bmad-method@7.2.1 install --directory /workspace --modules core-tools#v7.2.1,method#v7.2.1 --tools <tool> --yes --no-telemetry`, writes `_bmad/custom/config.toml` (`[core] output_folder = "{project-root}/outputs"`, `project_name`), then runs the `bmad` skill's `scripts/setup.py` with answers (core-tools `design_system = ""`, method `repo_topology = "monorepo"`). Optional modules: `creative`, `toolsmith`, `founder` (same repo and tag), `tea` and `bmad-loop` (own repositories, not covered by this source).

**7.x is a rebuild, not an upgrade.** v6 shims are gone. Every planning, UX and architecture document is now a **template** run by one engine, `bmad-facilitate`, usually reached through a persona. Epics, sprints and specs became a **ticket tree** run by Sofia (`bmad-agent-po`). Builds stop at `built`; only a person or an orchestrator marks a ticket `done`.

## Coming from 6.x

| 6.x name the old guide recommends | 7.2.1 |
|---|---|
| `bmad-help` | `bmad` (renamed) |
| `bmad-product-brief`, `bmad-prfaq` | removed → Mary (`bmad-agent-analyst`) → `bmad-facilitate` templates `brief`, `prfaq` |
| `bmad-prd` (+ `bmad-create-prd`, `bmad-edit-prd`, `bmad-validate-prd`) | removed → John (`bmad-agent-pm`) → `prd` / `prd-epic` / `prd-program`, intent `create`/`update`/`validate` |
| `bmad-ux` (+ `bmad-create-ux-design`) | removed → Sally (`bmad-agent-ux-designer`) → `ux-system` / `ux-epic` / `ux-quick` |
| `bmad-architecture` (+ `bmad-create-architecture`) | removed → Winston (`bmad-agent-architect`) → `arch-spine` / `arch-epic` / `arch-enterprise` |
| `bmad-spec` | removed → Sofia `SPEC` (a container ticket is the spec) |
| `bmad-create-epics-and-stories` | removed → Sofia `TICKETS` (slice) + `REFINE` (story files) |
| `bmad-sprint-planning`, `bmad-sprint-status`, `bmad-check-implementation-readiness` | removed → Sofia `BOARD` / `VALIDATE`, `tickets.py next` / `status` / `trace` |
| `bmad-correct-course` | removed → Sofia `REPLAN` |
| `bmad-create-story`, `bmad-dev-story` | removed → Sofia writes the story; `bmad-build` / `bmad-build-auto` build it |
| `bmad-quick-dev` / `bmad-dev-auto` / `bmad-checkpoint-preview` | renamed → `bmad-build` / `bmad-build-auto` / `bmad-walkthrough` |
| `bmad-build`, `bmad-build-auto`, `bmad-code-review`, `bmad-retrospective`, `bmad-qa-generate-e2e-tests`, `bmad-project-context` | same names, changed contracts (see §2) |
| `bmad-deep-recon`, `bmad-brainstorming`, `bmad-review`, `bmad-party-mode`, `bmad-forge-idea`, `bmad-customize`, `bmad-advanced-elicitation` | same names (core-tools) |
| `bmad-document-project`, `bmad-generate-project-context` | removed → `bmad-project-context`; code research → `bmad-deep-recon` (codebase) |
| `bmad-market-research`, `bmad-domain-research`, `bmad-technical-research` | removed → `bmad-deep-recon` |
| `bmad-review-adversarial-general`, `-edge-case-hunter`, `-verification-gap`, `bmad-editorial-review*` | removed → `bmad-review` lenses |
| `bmad-agent-analyst`, `-pm`, `-ux-designer`, `-architect`, `-dev` | same names; now route documents to `bmad-facilitate`; Amelia rebuilt; new Sofia `bmad-agent-po` |
| `bmad-agent-sm`, `-qa`, `-quick-flow-solo-dev`, `-tech-writer` | removed |
| bmb: `bmad-bmb-setup`, `bmad-agent-builder`, `bmad-workflow-builder`, `bmad-module-builder` / `bmad-eval-runner` | removed → toolsmith `bmad-toolsmith` / renamed → `bmad-eval` |
| cis: `bmad-cis-*` agents and workflows | removed → creative `bmad-creative-agent-director` (Clio) |
| wds: `wds-*`, `memory`, `sync` | no v7 module (absent from the installer's module list); the trigger map survives as the method template `trigger-map` |
| tea: `bmad-tea`, `bmad-testarch-*` | module `tea` from its own repo; contents not verified here |
| files `epics.md`, `sprint-status.yaml`, `stories.yaml`, `spec-<slug>.md`, `SPEC.md` | the ticket tree: `tickets.toml` + story files + `<type>-<slug>-plan.md` (plan owns status) |

### Migrating a 6.x project's documents

7.2.1 reads nothing from a 6.x tree. `method` ships one migration, 6 → 7 (`skills/method/bmod-method/migration-1.toml`), and the `bmad` skill runs it when asked to migrate (`skills/core-tools/bmad/references/migrate.md`).

**What it does.** It backs up `_bmad/` and the output folder to `/workspace/.v6-v7-migration-backup-<datetime>/` and writes its plan to `outputs/migration-v6-v7/migration-v6-v7.md`. Nothing else changes until the user approves the plan. Then:
- The planning folder becomes `outputs/initiative-<slug>/`, its slug taken from the project name.
- Each document moves as a whole folder and keeps its 6.x name: PRD, brief, UX, architecture, PRFAQ, research, readiness report, change proposal. The document's main file is renamed after its folder (`prds/prd-x-<date>/prd.md` → `initiative-<slug>/prd-x-<date>/prd-x-<date>.md`).
- `epics.md` becomes the initiative's `tickets/tickets.toml` plus one `tickets/epic-<slug>/epic-<slug>.md` per epic.
- Each `### Story N.M` becomes an `[[entry]]` in its epic's `tickets.toml`, with the old key kept in `v6_key`.
- A story file becomes `story-<slug>-plan.md` beside its entry, and the plan holds the status. By default an unstarted story's file folds into its entry, and the file moves to `archive-v6/`.
- Statuses map as follows: `review`/`in-review` → `in-review`; `drafted`/`contexted` → `ready-for-dev`; any other status is kept.
- The open `action_items` in `sprint-status.yaml` become `Action item:` lines in the initiative's Notes.
- Retros merge into `epic-<slug>-retrospective.md`.
- `epics.md`, `sprint-status.yaml`, `stories.yaml` and `SPEC.md` move to `archive-v6/` unchanged.
- Links inside `outputs/` are rewritten. Paths outside `outputs/` are only listed.
- `active_initiative` is set, and the run ends with `tickets.py status`.

`party-mode/`, `project-context.md` and files the migration does not recognise stay where they are.

**How to run it in Flow:**
- **Run it in an interactive session, never in a workflow step.** The migration asks questions and stops for the plan's approval.
- **Put the 6.x tree into `/workspace/outputs/` first.** The output folder is outside the repository checkouts (`/workspace/repo/<name>`) and starts empty in each session. Copy the tree in from wherever the project keeps it, and copy the result back afterwards. Files left in `outputs/` are collected as session assets.
- **The backup does not survive the session.** It lands outside `outputs/`, so it goes when the container does. The originals are still wherever the project keeps them.
- **Name the 6.x folders.** The migration looks for `modules.bmm.planning_artifacts` and `implementation_artifacts` in the 6.x config, and Flow's fresh 7.2.1 `_bmad/` has neither. Flow's 6.x installs used `outputs/planning-artifacts` and `outputs/implementation-artifacts`, the 6.x defaults under `--output-folder outputs`. Ask: "Invoke the skill `bmad` and run the method migration from 6 to 7. The 6.x planning folder is `outputs/planning-artifacts` and the implementation folder is `outputs/implementation-artifacts`."

**Workflow steps are not migrated.** Rewrite them by the table above and §5 if they:
- name a 6.x skill;
- read `epics.md` or `sprint-status.yaml`;
- use a 6.x document path;
- check `_bmad/bmm/config.yaml`. 7.x has no such file; its configuration is `_bmad/config.toml`.

## 1. The delivery model

Four activities, not a sequence; start where the inputs are: **Clarify** (Mary, `bmad-deep-recon`, `bmad-brainstorming`, `bmad-forge-idea`, `bmad-ingest`) → **Plan** (John, Sofia, Sally, Winston) → **Build and verify** (Amelia: `bmad-build`, `bmad-build-auto`, `bmad-code-review`, `bmad-walkthrough`, `bmad-qa-generate-e2e-tests`) → **Learn and adjust** (`bmad-retrospective`, then Sofia closes or replans).

Work is sized by **altitude**, lowest first: story → epic (`epic-*`, one capability) → initiative (`initiative-*`, several capabilities) → program (`program-*`, several initiatives). **The ticket is the spec**: each container file holds Capabilities (`CAP-N`, initiatives) or EARS Requirements (`E0X-REQ-xx`/`REQ-NN`, epics), Invariants (`INV-N`), OKRs (`OKR-N`), Done when, Boundaries, References; downstream skills read the ticket and trust it.

Typical chain: `brief`/`prfaq` (Mary) → `prd` (John) → `ux-system` (Sally) + `arch-spine` (Winston) → Sofia SPEC (initiative ticket) and TICKETS (epics) → per epic at inception: optional `prd-epic`/`ux-epic`/`arch-epic`, Sofia slices stories and refines them → `bmad-build`/`bmad-build-auto` per story → `bmad-code-review` → `tickets.py mark <ref> done` → `bmad-retrospective` → Sofia closes the epic. A small change skips all of it: one `bmad-build` run with free-text intent.

### Where output lands (`output_folder` = `/workspace/outputs`)

`<C>` below is `outputs/<active_initiative>` when one is set, else `outputs` (skills drop `/{active_initiative}` when unset).

| Artifact | Path |
|---|---|
| Facilitated document (brief, prfaq, prd, ux-*, arch-*, …) | `<C>/<id>-<slug>/<id>-<slug>.md` + declared companions (`DESIGN.md`, `EXPERIENCE.md`, `BRAND.md`), `<id>-<slug>-*.svg`, HTML view `<id>-<slug>.html`, sketches in `.working/` |
| Epic-altitude document (`prd-epic`, `arch-epic`, `ux-epic`) | `<epic folder>/<id>-<slug>/` (the persona passes this output path) |
| `brand-identity` / `document-template` | `outputs/branding/` / `_bmad/custom/facilitate-templates/template-<slug>.md` |
| Research | `<C>/research-<topic>/research-<topic>.md` + `claims.md`, `brief.md`, `imports/`, `digests/` (`research-briefing.html` on interactive runs only) |
| Brainstorm / forge / party | `<C>/brainstorm-<topic>/` (`ideas.md`, `brainstorm.html`, `brainstorm-<topic>.md`) / `<C>/forge-<slug>/forge-<slug>.md` / `<C>/party-<slug>/` |
| Ingest | original in `outputs/raw/`, cited note in `outputs/notes/` (or the caller's folder) |
| Build plan for a ticket | `<epic folder>/tickets/<type>-<slug>-plan.md` (`-<id>` added on a name collision); backlog tickets: `outputs/backlog/` |
| Build plan without a ticket | `<C>/plan-<slug>.md`; build-auto halts before a plan exists → `<C>/bmad-build-auto-result-<slug-or-timestamp>.md` |
| Deferred work | `<C>/deferred-work.md` (`bmad-build` split, `bmad-code-review` defers); `bmad-build-auto` uses the plan's `deferred:` list instead |
| Code review | dated block under `## Code Review` in the plan; with no plan, chat only |
| Retrospective / ADRs | `<epic folder>/epic-<slug>-retrospective.md` / approved `adr-<slug>.md` beside the code or in `docs/decisions/` |
| Walkthrough | `<C>/walkthrough-<slug>/` |
| E2E/API tests | the project's own test folders; report in chat, no summary file |
| Project context | managed block in the repo's `AGENTS.md` |
| Founder / Creative records | `company/` / `creative/` at the project root (defaults when the setup question is unanswered) |

**`active_initiative`** is a path relative to `output_folder` (`initiative-checkout`, `program-x/tickets/initiative-y`) under `[core]` in `_bmad/custom/config.user.toml`. Sofia writes it when she creates a top-level container while none is active; `bmad` sets, creates or clears it on request. Unset: exploratory runs (brief, research, brainstorm, forge, party, non-ticket builds) write under `outputs/` and Sofia/`bmad` later offer to move them into the new container; `tickets.py` picks the only top-level container, otherwise exits 1 "no active initiative".

### The ticket tree (repo store, the default when no tracker is configured)

```text
outputs/initiative-<slug>/
  initiative-<slug>.md   .memlog.md   prd-<slug>/  ux-system-<slug>/  arch-spine-<slug>/
  tickets/tickets.toml                  # [[epic]] tables in build order (or [[entry]] with no epics)
  tickets/epic-<slug>/
    epic-<slug>.md   epic-<slug>-retrospective.md   ux-epic-<slug>/
    tickets/tickets.toml                # [[entry]]: id, type story|spike|bug, title, description, verify, covers, after, hitl, risk, refine, plan_checkpoint, done_checkpoint
    tickets/story-<slug>.md             # Refined Story; refined: true once the user approves it
    tickets/story-<slug>-plan.md        # written by the build; holds status
outputs/backlog/                        # stories, bugs, spikes with no epic
```

Refs are `<epic id>.<entry id>` (`2.1`). Plan statuses: `draft`, `ready-for-dev`, `in-progress`, `in-review`, `built` (builds), `blocked` (build-auto halt), `done` (Sofia on the user's word, or `tickets.py mark`), `dropped` (Sofia). `tickets.py next` groups tickets into `ready_to_refine`, `ready_to_start`, `in_progress`, `blocked`; a prerequisite at `built` already unblocks. `refine = true` entries stay in `ready_to_refine` until their story file has `refined: true`.

`tickets.py` (`uv run _bmad/method/scripts/tickets.py --project-root /workspace <cmd>`, one JSON object per call; exit 0 ok, 2 store forbids it, 1 error): `next`, `status` (plus `drift`, `unpinned_after`, `undeclared_after`, `order_conflict`), `trace` (REQ/INV/OKR/`context:` coverage), `find <ref>` (entry, story file, epic file, `refined`, prerequisites, plan path), `body`, `pull <dir> <id>`, `mark <ref> <status> [--assignee] [--blocked <reason>]` (writes the plan; repo store only), `mirror`, `note`, `add`, `move`. On a program container `find`/`pull`/`mark`/`note`/`add`/`move` refuse.

**bmad-loop** (`bmad-code-org/bmad-loop`) is described only as a deterministic CLI/TUI orchestrator for unattended epic builds, reviews, verification and commits; how it runs an epic is not in this source. The contract it drives is `bmad-build-auto`'s (`docs/reference/autonomous-loop-contract.md`).

## 2. Headless vs interactive — the key constraint

There is no shared flag. Each skill names its own signal, and **when the signal is unclear the skill stays interactive**. Put the skill name, the word "headless" (or the skill's flag), the intent and every input path in the step instructions.

| Skill | Unattended? | Signal | Ends with |
|---|---|---|---|
| `bmad-facilitate` (any template) | Yes | caller says headless, "just give me X", or no person present; `fast` mode is still interactive | JSON `status` `complete`/`partial`/`blocked`, `intent`, `template`, `assumptions`, `open_questions`, `external_handoffs`; create adds `document`, `companions`; update adds `changes_summary`, `conflicts_with_prior_decisions`; validate adds `reviews`, `findings_summary` and writes no file |
| Mary, John, Sally, Winston | Yes | "headless, when the caller says so or no person is present": no greeting, no questions, pass headless to the engine | the engine's JSON |
| Sofia `bmad-agent-po` | Partly | "headless or autonomous" in the request; no flag | never invents product/UX answers: writes `Open question:`, `Source conflict:`, `Assumption:` lines, leaves epics with open discovery `refined: false`, runs checks, commits, reports. Slice and story approvals are the user's; how a headless run settles them is not stated |
| Amelia `bmad-agent-dev` | Not stated | — | her `UNATTENDED` item loops `bmad-build-auto` over `ready_to_start` tickets, skips `hitl`, stops at checkpoints |
| `bmad-build-auto` | Built for it | invoked by name; input `ticket <ref>`, a plan path, an intent file or free text; `Halt after planning.`; naming `oneshot`/`full` or `none`/`quick`/`thorough` adds `--set workflow.route=`/`workflow.review=` | plan frontmatter `status` `built`/`blocked`/`ready-for-dev`/`done` + `## Auto Run Result`, `blocked_reason`, `deferred`, `followup_review_recommended`, `warnings` |
| `bmad-build` | **No** | — | HALTs: pick among active plans, dirty tree or branch mismatch, multi-goal Split/Keep, numbered Open Questions, Checkpoint 1 (Approve and continue / Approve and stop / Review plan); ends `built` + local commit |
| `bmad-code-review` | Yes, opt-in | `--set workflow.interactive=false`, appended only when the invocation is clearly non-interactive (says not to ask, or a bot/CI/another workflow runs it) | never asks; default target = current branch vs default branch (or the plan's `baseline_revision` when a plan path is given); applies every `patch` finding (or a fix block with `no-code` → `workflow.fixes=handoff`); writes `## Code Review` into the plan, defers to `deferred-work.md`; report in chat; never changes status |
| `bmad-review` | Mostly | runs only when the request says "review"; asks only when the content is empty | JSON findings array + markdown, in chat unless `workflow.report_path` is customized |
| `bmad-deep-recon` | Yes | no interactive user | JSON `status`, `intent`, `type`, `report`, `claims_file`, `claims` counts, `open_questions`; bare research = run, a named report = process; `blocked` only when topic/folder cannot be inferred or a codebase ask has no bounded questions |
| `bmad-brainstorming` | Yes | machine signal only: `headless: true`, invoked by another skill or a non-TTY runner, or a prepend step declaring headless; any human message = interactive | the agent generates the ideas; JSON with `ideas`, `html`, `intent_doc`, `assumptions` |
| `bmad-retrospective` | Yes | `-H <epic folder\|id\|slug>`; `-H` with no epic stops and reports | retro doc; frontmatter `verdict` `accepted`/`accepted-with-open-items`/`rejected`, `headless: true`; ADRs only proposed; changes no status |
| `bmad-qa-generate-e2e-tests` | **No** | — | HALTs to pick the target if unnamed, to confirm the scenario list (always), and before adding a new harness |
| `bmad-project-context` | **No** | invoked by name | "Conversational always; the user approves every write" |
| `bmad-ingest` | Yes | caller says so or no person present | JSON `note`, `raw`, `template`, `unclear` |
| `bmad-shard-pro` | Yes | another skill invoked it with no user, or told to run without stopping | reports at the end |
| `bmad-walkthrough`, `bmad-forge-idea`, `bmad-advanced-elicitation`, `bmad-customize`, `bmad` | **No** | — | guided review / one question at a time / revision to apply or reject / approval before every write / setup asks config questions |
| `bmad-party-mode` | **No** | runs until the user ends it; an explicit `--non-interactive` run wraps up once its intent is served | discussion, optional HTML keepsake |

**Rule for unattended steps:** headless status `partial` or `blocked`, a build-auto `blocked`, and a retro `rejected` are needs-review or failure, never success. Read machine state from files (plan frontmatter, retro frontmatter), not chat prose.

## 3. Skill catalog

**core-tools** (always installed): `bmad` (advisor, setup, modules, migrations, active initiative) · `bmad-facilitate` (template engine: create/update/validate; "invoked by skill name only") · `bmad-deep-recon` (cited research: market, domain, technical, competitive, user-voice, academic-lit; also codebase and git history) · `bmad-brainstorming` · `bmad-forge-idea` (stress-test an idea with personas) · `bmad-review` (lenses: adversarial, edge-case-hunter, verification-gap for code; structure, prose for docs) · `bmad-advanced-elicitation` · `bmad-party-mode` · `bmad-ingest` (transcripts/threads → cited notes) · `bmad-shard-pro` (TOC or lossless split of long docs) · `bmad-customize` (`_bmad/custom/` overrides).

**method** (default): personas `bmad-agent-analyst`, `-pm`, `-po`, `-ux-designer`, `-architect`, `-dev` (§4) · `bmad-build` (interactive plan→code→review→verify, stops at `built`) · `bmad-build-auto` (one unattended iteration for an orchestrator) · `bmad-code-review` (parallel reviewer subagents, triage; default `thorough`) · `bmad-walkthrough` (guided human review of a diff) · `bmad-qa-generate-e2e-tests` (API/E2E tests for working features) · `bmad-retrospective` (judge a finished epic) · `bmad-project-context` (`AGENTS.md` block: setup/adopt/refresh/record/audit).

**Method facilitation templates** (run by `bmad-facilitate`; personas from each template's `agents:`). No template is marked interactive-only; every one runs headless, and what a headless run cannot ask becomes `[ASSUMPTION: …]` or an open question. Default output: `<C>/<id>-<slug>/<id>-<slug>.md` unless noted.

| Template | Persona | For · notes |
|---|---|---|
| `brief` | Mary | 1–2 page product brief · HTML view always · inputs only the user knows: the idea, who it is for, the aim |
| `prfaq` | Mary | working-backwards concept test · `order: fixed`, view always · headless needs customer, problem, why it matters, rough solution |
| `opportunity`, `business-case`, `narrative`, `brd` | Mary | worth-it check (fixed order) · funding go/no-go · strategy argument · business requirements (`step-by-step`) |
| `trigger-map` | Sally, Mary | user-psychology trigger map |
| `charter`, `experiment` | Mary, John | program mandate · one hypothesis test (fixed order) |
| `prd` | John | initiative PRD: OKRs, `INV-N`, epic map, Capabilities Matrix · `spec_lint` |
| `prd-epic`, `prd-program` | John | one capability's EARS requirements (epic folder) · program outcomes and initiative map · `spec_lint` |
| `srs`, `pitch`, `prototype-plan`, `launch` | John | regulated/contracted requirements (`step-by-step`, `spec_lint`) · shaped bet (view always) · quick build plan (`fast`) · release coordination |
| `ux-system` | Sally | initiative UX · companions `DESIGN.md`, `EXPERIENCE.md` |
| `ux-epic`, `ux-quick` | Sally | epic screens/flows (epic folder, `EXPERIENCE.md`, `spec_lint`) · single-flow spec (`fast`, `EXPERIENCE.md`) |
| `brand-identity`, `design-direction`, `website-design`, `ux-audit` | Sally | output `outputs/branding`, `DESIGN.md`+`BRAND.md`, view always · comps and taste dials (`DESIGN.md`) · marketing site (`DESIGN.md`, `EXPERIENCE.md`) · UI audit (fixed order, view always) |
| `arch-spine` | Winston | initiative stack, seams, `AD-n` invariants, contract index |
| `arch-epic`, `arch-enterprise`, `solution-design` | Winston | epic design against live code (epic folder, `spec_lint`) · program platform spine · RFC for sign-off |
| `api-design`, `migration-plan`, `tech-evaluation`, `production-readiness` | Winston | API contract · migration with rollback gates · build-vs-buy (fixed order) · pre-launch review |
| `agent-readiness`, `decision-record`, `postmortem`, `security-review` | Winston | repo readiness for agents (view always) · ADR (`fast`, `spec_lint`) · blameless postmortem (fixed order) · OWASP/STRIDE review |

Founder ships 17 templates (Nadia; pitch deck, investor update, pricing, lean canvas, …), Creative 8 (Clio; talk-script, story, presentation, problem-solve, …), core-tools `document-template`. `view: always` builds the HTML view at Close, headless included; `offer` builds it only with consent. `_bmad/custom/bmad-facilitate.toml` `[workflow] view = "never"` turns views off everywhere.

**Optional:** creative `bmad-creative-agent-director` · founder `bmad-founder-agent-advisor` (Python money math in `founder_numbers.py`) · toolsmith `bmad-toolsmith` (build/review/migrate skills) and `bmad-eval` · tea and bmad-loop (own repos).

## 4. Personas

| Persona | Name | Offers |
|---|---|---|
| `bmad-agent-analyst` | Mary, Business Analyst | analysis templates above; menu `BRAINSTORM` → `bmad-brainstorming`, `RESEARCH` → `bmad-deep-recon`, `CONTEXT` → `bmad-project-context` |
| `bmad-agent-pm` | John, Product Manager | product templates above; picks altitude: story → Sofia/`bmad-build`, epic `prd-epic`, initiative `prd`, program `prd-program` |
| `bmad-agent-ux-designer` | Sally, UX Designer | UX templates above, creative tools, Stitch/Figma/Claude Design handoffs |
| `bmad-agent-architect` | Winston, System Architect | architecture templates above; one story fitting repo patterns → `bmad-build`, no architecture doc |
| `bmad-agent-po` | Sofia, Product Owner | `SPEC` (input → program/initiative/epic ticket), `TICKETS` (slice, refine an epic, plan its stories), `REFINE` (one ticket; standalone → `backlog/`), `BOARD` (start/close/drop/assign via `mark`), `VALIDATE`, `REPLAN`, `STORE` (starter configs: repo, GitHub Issues, Jira, Linear, Notion, Trello) |
| `bmad-agent-dev` | Amelia, Builder | `BUILD`, `UNATTENDED`, `REVIEW`, `WALKTHROUGH`, `TESTS`, `RETRO` |

The four planning personas route every document to `bmad-facilitate` and support headless. Sofia stays off `bmad-facilitate` and never loads other specialists in her chat; on open product, UX or architecture questions she recommends the specialist in a fresh chat. Sofia and Amelia are rendered skills (they need `_bmad/`). A step may skip the persona and call `bmad-facilitate` directly: a standalone call passes topic, template (id, path or URL), rubric, output, stakes, `mode` and headless.

## 5. Mapping to workflow automation

Each step has `bmad_enabled: true`; steps pass artifacts as files under `/workspace/outputs/`. Glob for run folders (`outputs/**/prd-*/prd-*.md`) or take the path from the previous step's JSON.

**Name every skill as an action.** Write "Start here: invoke the skill `bmad-agent-pm` (BMAD John); John then invokes the skill `bmad-facilitate` with the `prd` template", not "John coaching the `prd` template" or "John runs the `prd` template in `bmad-facilitate`". In Flow trial runs (2026-12-07, Claude Code), steps worded "coaching" followed the step text and loaded neither skill. With "runs the template in", the persona loaded but one of five steps skipped the engine. With every invocation named, all eight planning steps (brief through readiness) loaded the skills they name by themselves. In an interactive step, also say to skip the persona's greeting and menu, since the step's own session opening replaces them.

1. **Research:** `bmad-deep-recon` headless, naming topic, decision and type → `research-<topic>/research-<topic>.md`.
2. **Brief:** `bmad-facilitate` headless, template `brief`, intent create, with the idea, audience and aim (or Mary, headless).
3. **PRD:** John headless, template `prd` (initiative) with the brief path. Quality gate: a second step with intent `validate`; it is read-only, so tell the agent to write the returned findings to a file.
4. **UX / architecture:** Sally `ux-system`, Winston `arch-spine`, headless, with the PRD path; per epic later `ux-epic` / `arch-epic` into the epic folder.
5. **Container:** Sofia, headless, `SPEC` from the PRD → `outputs/initiative-<slug>/initiative-<slug>.md`; she sets `active_initiative`. Then `TICKETS` to slice into epics.
6. **Stories (epic inception):** Sofia slices the epic and writes story files; the user approves each (`refined: true`). Make this an attended step or put an approval gate after it; unattended, expect `Open question:` lines and unapproved stories.
7. **Build:** unattended → `bmad-build-auto` on `ticket <ref>` (the word `ticket` is required), one ticket per step run; branch on the plan's `status`. Plan approval gate: add `Halt after planning.`, approve, run again. Attended → `bmad-build <ref>`.
8. **Review:** `bmad-code-review` non-interactive with the plan path (findings land in the plan) or `bmad-review` with "write the report to …".
9. **Accept:** a human gate, then `tickets.py mark <ref> done` (or Sofia `BOARD`).
10. **E2E tests:** `bmad-qa-generate-e2e-tests` is attended only.
11. **Epic close:** `bmad-retrospective -H <epic>`, read `verdict` from the retro's frontmatter; then Sofia closes the epic.

## 6. Pitfalls (verified in source)

- **`_bmad/` is required.** Rendered skills (`bmad-build`, `-build-auto`, `-code-review`, `-walkthrough`, `-qa-generate-e2e-tests`, `-retrospective`, `bmad-agent-po`, `bmad-agent-dev`) run `uv run --no-cache _bmad/scripts/render_skill.py … --require-version 2`; a missing or old script means "BMad is missing or out of date", an offer to run setup, and a stop. Other skills offer setup when `resolve_customization.py`/`resolve_config.py` is missing, and fall back to `customize.toml` on other failures.
- **uv, Python ≥3.11, PyPI.** Every helper script is a uv inline script (`requires-python >=3.11`); `render_skill.py` needs `jinja2`, `tickets.py`/`frontmatter.py` need `pyyaml`. `--no-cache` means each rendered-skill start resolves jinja2 again, so PyPI must be reachable. Without `uv` a rendered skill reports and stops.
- **Strict rendering.** A key in `_bmad/custom/<skill>.toml` that the skill's `customize.toml` does not declare halts rendering; so does a leftover v6 `review_layers`. Unquoted YAML like `title: Fix: login` in frontmatter halts `tickets.py`.
- **`bmad-build-auto` needs** blocking subagents (else `blocked` `no subagents`), a clean tree, a branch that fits the intent (judged against the epic for a ticket), and writable git metadata (`git add --refresh`). It commits locally, never pushes, never writes `done`, and only marks `blocked` through `tickets.py mark`. The source does not say whether untracked files (installed skills dirs, `_bmad/`, `skills-lock.json`, uncommitted `outputs/`) count as dirty: commit or ignore them before the step.
- **Sofia commits** changed ticket files on the current branch when `outputs/` is in a git repo (never pushes).
- **A bare ref is not a ticket.** `bmad-build-auto 2.1` is read as free text; its plan and status never reach the tree. Say `ticket 2.1`. With several containers and no `active_initiative`, `find` fails → `blocked` `ticket not resolved`.
- **Blocked is sticky.** A `blocked` (or `dropped`) plan halts every later run of that ticket; clear it with `tickets.py mark <ref> <draft|ready-for-dev|in-review>`. On `intent gap` the attempted change is saved as `<plan>.patch` and reverted.
- **Checkpoints are the orchestrator's job.** `bmad-build-auto` ignores `hitl`, `plan_checkpoint` and `done_checkpoint`; the step design must honor them.
- **Trackers break unattended status.** On a tracker store `tickets.py mark` exits 2, so build-auto cannot record status; unattended builds need the repo store.
- **Program containers** refuse build commands; point `active_initiative` at a child initiative.
- **Validate and review leave no file by default.** `bmad-facilitate` validate is read-only; `bmad-review` writes to chat unless `report_path` is set; `bmad-code-review` without a plan writes only its `defer` findings (to `deferred-work.md`); the rest stay in chat. Ask the agent to save the output.
- **`bmad-code-review` is interactive by default** (confirms target, asks for a plan, HALTs for numbered choices); non-interactive it applies every patch finding to the working tree without asking. Its lenses need subagents; without them it writes prompt files and asks a person to run them.
- **Brainstorming treats any human message as interactive**; Flow's step text must carry the machine signal (`headless: true`).
- **`bmad-deep-recon` Run needs web access**; without it the skill offers Draft/Process and does not fabricate. Interactive runs stop once at the plan gate.
- **Retro verdicts:** any unfinished ticket (not `built`, `done` or `dropped`) forces `rejected`, headless included; the retro changes no status, and only the retro file carries the verdict.
- **v6 settings are ignored:** `planning_artifacts`, `implementation_artifacts`, `project_knowledge`, `user_name`, `communication_language`, YAML configs. Old trees need the 6 → 7 migration ("Migrating a 6.x project's documents" above).
- **Optional module questions** (founder `record_folder`, creative `record_folder`/`voice_guide`) are not in Flow's answers; the skills fall back to `{project-root}/company` and `{project-root}/creative`, outside `outputs/`.
- **Network:** the installer clones each module from GitHub through `npx skills add`, then reads the install with `setup.py --status`, which fetches each module's record from GitHub; an unreachable record is reported as `could-not-check`, not an error.

## Appendix — source paths

Repo `BMAD-METHOD@v7.2.1`: `CHANGELOG.md` (v7.0.0–v7.2.1) · `skills/*/bmod-*/{bmod.toml,retired.toml}`, `skills/method/bmod-method/migration-1.toml` · `skills/core-tools/bmad/{SKILL.md,references/setup.md,references/initiative.md,scripts/render_skill.py,scripts/setup.py,scripts/config_utils.py}` · `skills/core-tools/bmad-facilitate/{SKILL.md,customize.toml,references/headless.md,references/finalize.md,references/update-validate.md}` · `skills/method/bmod-method/{doc-templates/template-*.md,doc-templates/guidance-method.md,scripts/tickets.py}` · `skills/method/bmad-agent-*/{SKILL.md,workflow.md,customize.toml,references/*.md}` · `skills/method/bmad-build{,-auto}/{SKILL.md,workflow.md,step-0*.md,customize.toml,plan-template.md}` · `skills/method/bmad-code-review/{SKILL.md,customize.toml,step-0*.md}` · `skills/method/bmad-retrospective/{workflow.md,references/retro-document.md,references/acceptance-verdict.md}` · `skills/method/bmad-qa-generate-e2e-tests/workflow.md` · `skills/method/bmad-project-context/SKILL.md` · `skills/core-tools/{bmad-review,bmad-deep-recon,bmad-brainstorming,bmad-ingest,bmad-shard-pro,bmad-party-mode}/SKILL.md` (+ `customize.toml`, `references/headless.md`) · `docs/reference/{ticket-tree.md,autonomous-loop-contract.md,configuration.md,skills-and-agents.md}`, `docs/start/how-bmad-works.md`. Tarball `bmad-method@7.2.1`: `README.md`, `modules.yaml`, `src/bmad-scripts.js`.

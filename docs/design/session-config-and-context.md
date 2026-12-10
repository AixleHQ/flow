# Session Config & Context

**Date:** 2026-02-28
**Status:** Built 2026-03-02 (commit `2b11e173f`, no PR): both stages, including migration phases 1–5 of §2.8.3. Where the build departs:
the workflow-step half of §1.6.3 lives in `SessionService.build_for_workflow_step` (runtime priority chain, then
`SessionConfigResolver.resolve`), which `LaunchStepSessionActivity` only calls; and since #309 the task prompt is not
an `AGENT_PROMPT` env var but a file (§2.8.2). §2.1 and the "Before" half of §2.8.1 describe the code before the build.
**Author:** Artem Petrov + AI Analysis

---

## Overview: A Two-Stage Pipeline

Starting an agent session is a two-stage pipeline. Both stages take a single
`TerminalSession` as input and figure everything else out themselves — the
caller never decides which session type it is dealing with.

1. **Config resolution** — `SessionConfigResolver.resolve(session)` decides
   *what the session runs with*: which agent runtime, persona, tools, skills,
   MCP servers, repositories, and input assets apply, and in which mode. It
   determines the session type (standalone / workflow / board-triggered) and
   assembles the resource set by cascading additively through the workflow,
   step, run, and board-task layers.

2. **Context construction** — `SessionContextConstructor.build(session)` decides
   *what the agent knows*: it assembles the XML-structured context prompt (the
   runtime's context file, `Agents::*Adapter#context_file_path`) from a pipeline of
   composable builders, each contributing prioritized sections.

The first stage feeds the second: the resolved config (runtime, persona,
resource ids) is exactly the material the context builders describe to the
agent. This document covers both stages — **Part 1** is the config cascade,
**Part 2** is the context constructor.

### Related Documents

| Document | Description |
|----------|-------------|
| [Workflow Architecture](../architecture/workflows.md) | Workflow, Steps, SubSteps, execution model |
| [Architecture](../architecture/index.md) | Core architecture decisions |
| [BMAD Structure Analysis](./bmad.md) | Why XML + config + critical notes work |

---

## Table of Contents

- [Part 1 — Session Config Cascade](#part-1--session-config-cascade)
  - [1.1 Problem Statement](#11-problem-statement)
  - [1.2 Core Principle: Additive, Not Override](#12-core-principle-additive-not-override)
  - [1.3 Where each value comes from](#13-where-each-value-comes-from)
  - [1.4 Full table](#14-full-table)
  - [1.5 SessionConfigResolver](#15-sessionconfigresolver)
  - [1.6 Required changes](#16-required-changes)
  - [1.7 Examples](#17-examples)
  - [1.8 UI: Workflow Builder](#18-ui-workflow-builder)
  - [1.9 Traceability](#19-traceability)
  - [1.10 Open Questions](#110-open-questions)
- [Part 2 — Session Context Constructor](#part-2--session-context-constructor)
  - [2.1 Problem Statement](#21-problem-statement)
  - [2.2 Design Goals](#22-design-goals)
  - [2.3 XML-Structured Context: Why and How](#23-xml-structured-context-why-and-how)
  - [2.4 Architecture: Context Constructor Pipeline](#24-architecture-context-constructor-pipeline)
  - [2.5 Builders: Detail Design](#25-builders-detail-design)
  - [2.6 Renderer: XML-Markdown Format](#26-renderer-xml-markdown-format)
  - [2.7 Session Type Matrix](#27-session-type-matrix)
  - [2.8 Integration Plan](#28-integration-plan)
  - [2.9 Token Budget Considerations](#29-token-budget-considerations)
  - [2.10 Validation & Testing](#210-validation--testing)
  - [2.11 JSON Traceability Interface](#211-json-traceability-interface)
  - [2.12 Clean Interface Design Principles](#212-clean-interface-design-principles)
  - [2.13 Open Questions](#213-open-questions)

---

# Part 1 — Session Config Cascade

*How session config and resources resolve & merge (`SessionConfigResolver`).*

## 1.1 Problem Statement

Starting a session requires a set of parameters: agent_runtime, tools, skills, mcp_servers, repositories, assets. Right now these parameters are set in different places and it is unclear how they combine — especially on an auto-trigger of a workflow from the board.

## 1.2 Core Principle: Additive, Not Override

### Session-centric API

A single entry point: `SessionConfigResolver.resolve(session)`. The input is a `TerminalSession`; the resolver itself determines the session type (standalone / workflow / board-triggered) and assembles the config.

```ruby
config = SessionConfigResolver.resolve(session)
# => { session_type: :workflow, agent_runtime: "claude_code", tool_ids: [...], ... }
```

### Additivity

Resources **accumulate** from top to bottom. Each level **adds to** but does not overwrite.

```
Workflow session resources = Step resources
                           + Workflow base resources
                           + Workflow Run inputs (user at start)
                           + Board Task assets (on auto-trigger)

Standalone session resources = what the user selected in the UI
```

The only **non-additive** value is `agent_runtime`. It is scalar and is resolved by priority.

## 1.3 Where each value comes from

### 1.3.1 agent_runtime

A scalar value. Resolved by priority (first non-empty wins):

```
1. step.required_agent_runtime     ← the step REQUIRES a specific runtime
2. workflow_run.agent_runtime      ← user override on a manual launch
3. the member's runtime order      ← first runtime in it that can start (from Profile), per company,
                                      leaving out the runtimes this run stopped on (quota, login)
4. "claude_code"                   ← hardcoded fallback
```

**A step may require a specific runtime.** For example, the "Code Generation" step may require `claude_code`, because only it supports the needed capabilities. If `step.required_agent_runtime` is set — it overrides everything else.

**New field on Step:** `required_agent_runtime` (string, nullable). If set, it is used unconditionally.

On the **Profile** page the user sees their AgentCredentials in their runtime order and moves them up or down; a runtime connected for the first time joins the end.

**Field on CompanyMembership:** `runtime_order` (`string[]`, since 2026-12-07; it replaced `default_agent_credential_id`, see [runtime-order.md](runtime-order.md)). Credentials and their order are per company: the membership in the session's company holds them, never the user. A runtime connected for the first time joins the end of the order.

```ruby
def resolve_agent_runtime
  step&.required_agent_runtime.presence ||
    workflow_run&.agent_runtime.presence ||
    Agents::RuntimeOrder.pick(credentials.to_a, membership&.runtime_order || [])&.agent_type ||
    "claude_code"
end
```

`membership` is `SessionCompany.membership_for(session)` and `credentials` is `SessionCompany.agent_credentials_for(session)`. `Agents::RuntimeOrder.pick` returns the first credential in the member's order that can start a session (`AgentCredential#launchable?`), else the first in order (see [runtime-order.md](runtime-order.md)).

### 1.3.2 configured_agent (persona)

Scalar. Set on the Step.

```
configured_agent = step.agent_id
```

Each step knows which persona it needs (Architect, PM, Analyst). Not inherited, not accumulated.
A standalone session keeps the agent picked for it (`session.configured_agent_id`).

### 1.3.3 tools, skills, mcp_servers — additive

Each level **adds** its own. The final set is the union.

```ruby
def resolve_tool_ids(workflow, step)
  (workflow.base_tool_ids + step.tool_ids).uniq
end

def resolve_skill_ids(workflow, step)
  (workflow.base_skill_ids + step.skill_ids).uniq
end

def resolve_mcp_server_ids(workflow, step)
  (workflow.base_mcp_server_ids + step.mcp_server_ids).uniq
end
```

**Workflow** sets the "base" tools available to all steps (for example, context7 MCP for documentation). **Step** adds step-specific ones (for example, the security_scan tool for the Code Review step).

### 1.3.4 Workflow: "give everything" mode

A separate flag on Workflow: `inherit_all_project_resources` (boolean, default: false).

If `true` — all of the project's tools, skills, mcp_servers are automatically available in all steps. Step can still add its own on top.

```ruby
def resolve_tool_ids(workflow, step, project)
  base = workflow.inherit_all_project_resources ? project_tool_ids(project) : []
  (base + workflow.base_tool_ids + step.tool_ids).uniq
end
```

### 1.3.5 repositories

Additive over the run, the workflow and the step; the project's repositories only
when nothing is named and the workflow inherits all project resources
(`SessionConfigResolver#workflow_session_repository_ids`):

```ruby
def workflow_session_repository_ids
  explicit = (workflow_run.repository_ids + workflow.base_repository_ids + step.repository_ids).uniq
  return explicit if explicit.any?
  return project_repository_ids if workflow.inherit_all_project_resources

  []
end
```

On a manual workflow launch the user selects repos; a step can add its own.

### 1.3.6 input_assets — additive

Sources are combined:

```ruby
def resolve_input_asset_ids(workflow, workflow_run, step, board_task)
  ids = []

  # 1. Workflow-level assets (configured in the workflow builder)
  ids += workflow.base_asset_ids

  # 2. Step-level assets
  ids += step.asset_ids

  # 3. Run-level assets (user selected at manual start)
  ids += workflow_run.input_asset_ids || []

  # 4. Board task assets (on auto-trigger) — NOT YET IMPLEMENTED
  #    TaskAsset is a Shrine-uploaded file, not a reference to Asset.
  #    board_task_asset_ids is currently stubbed to [] with a TODO — board
  #    assets are not yet contributed until task_assets gains an asset_id.

  ids.uniq
end
```

> **Note:** board task assets are a planned source but currently return `[]`
> (see the `board_task_asset_ids` stub in §1.5). Workflow-base, step, and run
> assets are the sources actually merged today.

## 1.4 Full table

| Parameter | Type | Source | Additivity |
|----------|-----|----------|-------------|
| `agent_runtime` | scalar | Step required → WorkflowRun override → Membership default → latest credential → `claude_code` | No, priority chain |
| `configured_agent` | scalar | Step.agent_id (standalone: the session's own) | No, scalar |
| `tools` | set | Workflow.base + Step + (Project if inherit_all) | Yes, union |
| `skills` | set | Workflow.base + Step + (Project if inherit_all) | Yes, union |
| `mcp_servers` | set | Workflow.base + Step + (Project if inherit_all) | Yes, union |
| `config_items` | set | Workflow.base + Step + (Project if inherit_all), plus items an attached MCP server names (`config_item:NAME`) | Yes, union |
| `repositories` | set | WorkflowRun + Workflow.base + Step (union); Project only if nothing is named and inherit_all | Union, then fallback |
| `input_assets` | set | Workflow.base + Step + WorkflowRun (user) [+ BoardTask, not yet impl] | Yes, union |
| `mode` | scalar | WorkflowRun.step_auto_run? + WorkflowRun.mode + Step.allow_non_interactive | No, resolved |
| `bmad_enabled` | scalar | Step.bmad_enabled (standalone: the session's own) | No, scalar |

A standalone session takes these values from the session itself, as the user picked them; the config
items its MCP servers name are added for it too.

`config_items` is entitlement, not delivery: nothing is injected into the container. It is the set
`get_config_item` may decrypt, and `SessionConfigResolver#resolve_config_item_ids` is public because
that tool, its injection rule (`Tools::InjectionRules`), `Sessions::SecretRedactor` and the `ConfigItems`
builder call it directly.

## 1.5 SessionConfigResolver

A single entry point — `TerminalSession`. The resolver itself determines the session type and assembles the config.
Two more public methods sit beside `resolve`: `resolve_with_breakdown` returns each value with where it came
from (`SessionContextConstructor` stores it as `config_resolution`, §1.9), and `resolve_config_item_ids` (§1.4)
is called directly by the tool layer. The sketch below does not define them.

```ruby
class SessionConfigResolver
  attr_reader :session

  def self.resolve(session)
    new(session).resolve
  end

  def initialize(session)
    @session = session
  end

  def resolve
    {
      session_type: session_type,
      agent_runtime: resolve_agent_runtime,
      configured_agent_id: resolve_configured_agent_id,
      tool_ids: resolve_tool_ids,
      skill_ids: resolve_skill_ids,
      mcp_server_ids: resolve_mcp_server_ids,
      config_item_ids: resolve_config_item_ids,
      repository_ids: resolve_repository_ids,
      input_asset_ids: resolve_input_asset_ids,
      mode: resolve_mode,
      bmad_enabled: resolve_bmad_enabled
    }
  end

  private

  # --- Session navigation (same pattern as SessionContextConstructor) ---

  def user            = session.user
  def membership      = SessionCompany.membership_for(session)
  def credentials     = SessionCompany.agent_credentials_for(session)
  def project         = session.project
  def step_run        = session.step_run
  def workflow_run    = step_run&.workflow_run
  def workflow        = workflow_run&.workflow
  def step            = step_run&.step
  def board_task      = workflow_run&.board_task

  def workflow_session? = step_run.present?
  def board_triggered?  = workflow_session? && board_task.present?

  def session_type
    if board_triggered?
      :board_triggered
    elsif workflow_session?
      :workflow
    else
      :standalone
    end
  end

  # --- Scalar ---

  def resolve_agent_runtime
    return session.agent_type if standalone_session?

    step&.required_agent_runtime.presence ||
      workflow_run&.agent_runtime.presence ||
      Agents::RuntimeOrder.pick(credentials.to_a, membership&.runtime_order || [])&.agent_type ||
      "claude_code"
  end

  def resolve_configured_agent_id
    return session.configured_agent_id if standalone_session?

    step&.agent_id
  end

  def resolve_bmad_enabled
    standalone_session? ? session.bmad_enabled? : (step&.bmad_enabled || false)
  end

  def resolve_mode
    return session.mode if standalone_session?

    auto = workflow_run.step_auto_run?(step.id)
    return "non_interactive" if auto == true
    return "non_interactive" if workflow_run.mode.non_interactive?
    return "non_interactive" if workflow_run.mode.mixed? && step.allow_non_interactive && auto != false

    "interactive"
  end

  # --- Additive sets ---

  def resolve_tool_ids
    return session.tool_ids unless workflow_session?

    ids = []
    ids += project_tool_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_tool_ids || []
    ids += step&.tool_ids || []
    ids.uniq
  end

  def resolve_skill_ids
    return session.skill_ids unless workflow_session?

    ids = []
    ids += project_skill_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_skill_ids || []
    ids += step&.skill_ids || []
    ids.uniq
  end

  def resolve_mcp_server_ids
    return session.mcp_server_ids unless workflow_session?

    ids = []
    ids += project_mcp_server_ids if workflow&.inherit_all_project_resources
    ids += workflow&.base_mcp_server_ids || []
    ids += step&.mcp_server_ids || []
    ids.uniq
  end

  def resolve_input_asset_ids
    ids = []

    if workflow_session?
      ids += workflow&.base_asset_ids || []
      ids += step&.asset_ids || []
      ids += workflow_run&.input_asset_ids || []
    else
      ids += session.input_asset_ids || []
    end

    ids += board_task_asset_ids # currently always [] — see stub below
    ids.uniq
  end

  def resolve_repository_ids
    if workflow_session?
      workflow_session_repository_ids # run + workflow base + step; project repos only when inheriting
    else
      session.repository_ids.presence || []
    end
  end

  # --- Helpers ---

  def standalone_session? = !workflow_session?

  def project_tool_ids
    Tool.visible_for_project(project).pluck(:id)
  end

  def project_skill_ids
    Skill.visible_for_project(project).pluck(:id)
  end

  def project_mcp_server_ids
    MCPServer.visible_for_project(project).pluck(:id)
  end

  def project_repository_ids
    Repository.visible_for_project(project).pluck(:id)
  end

  # NOT YET IMPLEMENTED — stubbed to [] with a TODO.
  # TaskAsset is a Shrine-uploaded file, not a reference to Asset. Once
  # task_assets gains an asset_id column, this will become:
  #   board_task.task_assets.where.not(asset_id: nil).pluck(:asset_id)
  def board_task_asset_ids
    []
  end
end
```

## 1.6 Required changes

### 1.6.1 CompanyMembership — runtime order

Replaced on 2026-12-07 by the member's runtime order: see [runtime-order.md](runtime-order.md).

```ruby
# Field on company_memberships:
# runtime_order: string[]   # AgentRuntime ids, the order a step that pins none tries them
#
# On AgentCredential:
# after_create :join_runtime_order   # a runtime connected for the first time joins the end
```

Configured on the **Profile** page, per company: the Agent Runtimes card lists connected agents in this order, which you change by dragging them. `default_agent_runtime` is the first of them that can start a session now.

### 1.6.2 Workflow — base resources + inherit_all

The flag `inherit_all_project_resources` lives in the workflow's `config` jsonb.
The base lists (`base_tool_ids`, `base_skill_ids`, `base_mcp_server_ids`,
`base_asset_ids`, `base_repository_ids`, `base_config_item_ids`) are rows of
`workflow_resource_links`, one foreign key per resource kind with
`ON DELETE CASCADE`, so deleting a resource drops it from every list that named
it. A step's own lists are `step_resource_links` in the same shape
(`ResourceLists`, `ResourceLink`).

The builder, the API and templates still send the base lists inside `config`;
`Workflow#config=` takes them out and they are written as links on save.
`Workflow#linked_config` puts them back for whatever reads a whole config
(snapshots, duplicates, the data-flow check).

### 1.6.3 LaunchStepSessionActivity — use the Resolver

Built in `SessionService.build_for_workflow_step`, which `LaunchStepSessionActivity` calls: it picks the
runtime by the full chain (step, run, membership default, latest credential, `claude_code`), then runs
`SessionConfigResolver.resolve(session)`.

```ruby
# Before the build:
agent_type = workflow_run.agent_runtime || "claude_code"
# tools, skills, mcp_servers are taken only from the step

# After:
config = SessionConfigResolver.resolve(session)
# config[:tool_ids] = workflow.base + step (union)
# config[:session_type] = :workflow / :board_triggered / :standalone
```

## 1.7 Examples

### Example 1: Manual workflow launch

```
Input: session (session.step_run → workflow_run → workflow)

Membership: default_agent_runtime = "gemini_cli"
User selects at start: repos=[1,3], assets=[10], does not change runtime

Workflow:
  inherit_all: false
  base_tools: [context7_id]
  base_assets: [template_id]

Step 1 (Create Architecture):
  agent: Architect
  tools: [cloc_id, security_scan_id]
  skills: [arch_skill_id]

SessionConfigResolver.resolve(session):
  session_type      = :workflow
  agent_runtime     = gemini_cli       (membership default credential)
  configured_agent  = Architect        (step)
  tools             = [context7, cloc, security_scan]  (workflow + step)
  skills            = [arch_skill]     (step)
  repositories      = [1, 3]          (user selected at run start)
  input_assets      = [template, 10]  (workflow base + user run)
```

### Example 2: Step requires a specific runtime

```
Input: session (session.step_run → workflow_run → workflow)

Membership: default_agent_runtime = "gemini_cli"

Workflow: (the same as in example 1)

Step 2 (Code Generation):
  agent: Developer
  required_agent_runtime: "claude_code"   ← the step REQUIRES claude_code
  tools: [code_gen_id]

SessionConfigResolver.resolve(session):
  session_type      = :workflow
  agent_runtime     = claude_code        (step required — overrides membership default)
  configured_agent  = Developer          (step)
  tools             = [context7, code_gen]  (workflow + step)
```

### Example 3: Auto-trigger from the board

```
Input: session (session.step_run → workflow_run → board_task)

Membership (task assignee's): default_agent_runtime = "claude_code"
Board task: assets attached: [doc.pdf, spec.md]

Workflow:
  inherit_all: true     ← all project resources are available
  base_tools: []
  base_assets: []

Step 1 (Tech Design):
  agent: Architect
  tools: [security_scan_id]

SessionConfigResolver.resolve(session):
  session_type      = :board_triggered
  agent_runtime     = claude_code             (membership default credential)
  configured_agent  = Architect               (step)
  tools             = [all project tools] + [security_scan]  (inherit_all + step)
  skills            = [all project skills]    (inherit_all)
  mcp_servers       = [all project mcp]       (inherit_all)
  repositories      = [all project repos]     (project fallback)
  input_assets      = []                      (board task attachments are not contributed)
```

### Example 4: Standalone session

```
Input: session (session.step_run = nil)

On standalone start, the UI populates the membership's default_agent_runtime
into the agent_type field. The user can change it, but by default it is their default.

The user selects tools, repos, assets. Runtime is already prefilled.

SessionConfigResolver.resolve(session):
  session_type      = :standalone
  agent_runtime     = gemini_cli            (session.agent_type — prefilled default, user did not change)
  configured_agent  = Analyst               (session.configured_agent_id — picked by user, nil if none)
  tools             = [tool1, tool2]         (session.tool_ids — selected by user)
  skills            = [skill1]               (session.skill_ids — selected by user)
  repositories      = [repo1]               (session.repository_ids — selected by user)
  input_assets      = [asset1]              (session.input_asset_ids — selected by user)
```

## 1.8 UI: Workflow Builder

In the Workflow Builder, the "Base Resources" section:

```
┌─ Workflow: Code Review Pipeline ──────────────────┐
│                                                    │
│  ☐ Inherit all project resources                   │
│                                                    │
│  Base Resources (available in all steps)            │
│  Tools:       [context7]  [+ Add]                  │
│  Skills:      []  [+ Add]                          │
│  MCP Servers: [context7]  [+ Add]                  │
│  Assets:      [code-standards.md]  [+ Add]         │
│                                                    │
│  Steps                                             │
│  1. Security Scan  [CodeAnalyst]                   │
│     + tools: [security_scan]                       │
│     Effective: context7, security_scan             │
│                                                    │
│  2. Architecture Review  [Architect]               │
│     + tools: [cloc]                                │
│     Effective: context7, cloc                      │
│                                                    │
└────────────────────────────────────────────────────┘
```

"Effective" — a hint that shows the resulting set (base + step).

## 1.9 Traceability

A `config_resolution` section is added to `ContextResult.to_json_hash` (see
[Part 2, §2.11](#211-json-traceability-interface)):

```json
{
  "config_resolution": {
    "agent_runtime": "claude_code",
    "agent_runtime_source": "runtime_order",
    "tools": {
      "from_project_inherit_all": [1, 2, 3],
      "from_workflow_base": [4],
      "from_step": [5, 6],
      "resolved": [1, 2, 3, 4, 5, 6]
    },
    "input_assets": {
      "from_workflow_base": [10],
      "from_run_user": [],
      "from_board_task": [],
      "resolved": [10]
    }
  }
}
```

## 1.10 Open Questions

| # | Question | Leaning |
|---|----------|---------|
| 1 | `inherit_all` — a single flag or per-resource (inherit_all_tools, inherit_all_skills...)? | A single flag — simpler. If you need all, you usually need all |
| 2 | Can a step **exclude** a tool from the workflow base? | No. Additive = add only. If needed — do not put it in the base |
| 3 | Are repos also additive or fallback? | Additive: run + workflow base + step repositories; the project's repositories only when nothing is named and the workflow inherits all project resources |
| 4 | Board task description → an addition to step instructions? | A separate story, not in scope. For now the task description lives in the board-context section (Epic 27) |

---

# Part 2 — Session Context Constructor

*How the agent context prompt is built (`SessionContextConstructor`).*

## 2.1 Problem Statement

The context for agent sessions is currently assembled in **three different places**, each of which knows only about "its own" part:

| Component | What it assembles | Problem |
|-----------|-------------|----------|
| `SessionContextService#build_context_content` | Persona, MCP, tools, skills, repos, workspace layout | Plain markdown without prioritization. No workflow/board context |
| `WorkflowStepStrategy#build_workflow_prompt` | Step instructions, sub-steps, repos, input assets | Duplicates part of SessionContextService. Goes into `AGENT_PROMPT` separately |
| `BoardContextResolver` | Board → project mapping | Used only inside the board MCP tools, not injected into the prompt |

### Key problems

1. **No single pipeline** — context is scattered across strategies and services
2. **No prioritization** — everything is plain markdown, the LLM may ignore critical instructions
3. **No composability** — adding a new layer (board, task, custom instructions) requires edits in several places
4. **Board context is invisible to the agent** — the agent does not know about the task, column, or board until it calls an MCP tool
5. **Duplication** — repos and assets are described both in the context file and in the workflow prompt

## 2.2 Design Goals

1. **Single constructor** — one pipeline assembles the entire context for any type of session
2. **XML-structured sections** — the LLM follows structured tags better than plain markdown
3. **Composable layers** — each layer (base, agent, workflow, board, step) is a separate builder
4. **Priority levels** — critical / important / informational sections with different "strength"
5. **Deterministic order** — the order of sections is predictable and optimal for attention
6. **Testable** — each builder is tested in isolation

## 2.3 XML-Structured Context: Why and How

### 2.3.1 Why XML tags in prompts

From the analysis of BMAD-METHOD (and confirmed in practice in Cursor, Claude, Gemini):

| Reason | Rationale |
|---------|-------------|
| **Reduces "lost in the middle"** | XML tags create visual and semantic "anchors" that the model returns to |
| **Prioritization without repetition** | `<critical-rules>` carries more weight than a regular markdown header — the model "sees" it |
| **Machine-readability** | Tags can be parsed, validated, and tested automatically |
| **Less ambiguity** | A closing tag (`</step-instructions>`) explicitly signals the end of a section |
| **Nesting** | XML allows logical grouping (workflow > step > sub-steps) without ambiguity |

### 2.3.2 Our XML DSL convention

```xml
<section name="..." priority="critical|important|info">
  Content here
</section>
```

**Priority levels:**
- `critical` — rules the agent MUST follow. A violation = a bug. Placed at the beginning and the end of the context (sandwich pattern)
- `important` — context that affects the quality of the work. Skipping it ≠ an error, but it degrades the result
- `info` — reference information. Can be used as needed

### 2.3.3 Practical tags

| Tag | Purpose | Priority |
|-----|-----------|----------|
| `<critical-rules>` | Mandatory behavior rules | critical |
| `<aixle_builder_role>`, `<aixle_builder_project>`, `<aixle_builder_tools>` | Aixle Builder sessions only: role, project snapshot, tool catalog | critical, important, important |
| `<agent-role>` | Persona, communication style, principles | important |
| `<session-context>` | Session ID, mode, project, language | info |
| `<workspace>` | Directory layout, file rules | important |
| `<workflow-context>` | Workflow name, mode, run info | important |
| `<trigger-message>` | The chat message that started the run | critical |
| `<current-step>` | Step instructions | critical |
| `<earlier-files>` | Files earlier steps wrote, copied into `/workspace/assets/` | important |
| `<sub-steps>` | Sub-step checklist with statuses | important |
| `<previous-steps>` | History from prior steps | info |
| `<tracker-trigger>`, `<pull-request-trigger>`, `<webhook-trigger>` | The tracker event, pull-request event or webhook request that started the run | critical |
| `<board-context>` | Board task, column, related tasks | important |
| `<shell-tools>`, `<mcp-servers>`, `<custom-tools>` | Shell commands, MCP servers, tools | info |
| `<available-resources>` | Repos, assets, skills | info |
| `<available-config-items>` | Config items the agent may read, by name | important |
| `<bmad-method>` | BMAD Method instructions (when enabled) | info |
| `<output-rules>` | Where/how to save results | critical |
| `<session-completion>` | Non-interactive only: end with `finish_session` / `fail_session` | critical |

## 2.4 Architecture: Context Constructor Pipeline

### 2.4.1 High-Level Flow

```
SessionContextConstructor.build(session)
  │
  ├─→ CriticalRules             (always)      → critical-rules
  ├─→ AixleBuilder              (if aixle)    → aixle_builder_role, _project, _tools
  ├─→ AgentRole                 (if agent)    → agent-role
  ├─→ SessionInfo / Workspace   (always)      → session-context, workspace
  ├─→ WorkflowContext           (if workflow)  → workflow-context, trigger-message, current-step,
  │                                              earlier-files, sub-steps, previous-steps
  ├─→ TrackerContext            (if tracker)   → tracker-trigger
  ├─→ PullRequestContext        (if PR event)  → pull-request-trigger
  ├─→ WebhookContext            (if webhook)   → webhook-trigger
  ├─→ BoardContext              (if board)     → board-context
  ├─→ Tools                     (always)      → shell-tools, mcp-servers, custom-tools
  ├─→ Resources                 (if any)       → available-resources
  ├─→ ConfigItems               (if any)       → available-config-items
  ├─→ BmadMethod                (if bmad)      → bmad-method
  ├─→ OutputRules               (not aixle)    → output-rules
  ├─→ SessionCompletion         (non-interactive) → session-completion
  │
  └─→ Renderer.render(sections, format: :xml_markdown)
        │
        └─→ Context file (`Agents::*Adapter#context_file_path`)
```

The context file is per runtime:

| Runtime | Context file |
|---------|--------------|
| `claude_code` | `~/.claude/CLAUDE.md` |
| `codex`, `cursor_cli` | `/workspace/AGENTS.md` |
| `gemini_cli`, `antigravity_cli` | `~/.gemini/GEMINI.md` |
| `copilot_cli` | `~/.copilot/copilot-instructions.md` |
| `grok` | `~/.grok/rules/aixle-session-context.md` |
| `kiro_cli` | `~/.kiro/steering/aixle-session-context.md` |
| `opencode` | `~/.config/opencode/aixle-session-context.md` (listed in the config's `instructions`) |

### 2.4.2 Value Objects

Clean, frozen value objects with validation — no bare hashes or mutable structures.

```ruby
class ContextSection
  PRIORITIES = %i[critical important info].freeze
  POSITIONS  = %i[top middle bottom footer].freeze # :footer is below bottom, for session-completion only

  attr_reader :tag, :priority, :content, :position_hint, :builder_name

  def initialize(tag:, priority:, content:, position_hint: :middle, builder_name: nil)
    raise ArgumentError, "unknown priority: #{priority}" unless PRIORITIES.include?(priority)
    raise ArgumentError, "unknown position: #{position_hint}" unless POSITIONS.include?(position_hint)
    raise ArgumentError, "tag required" if tag.blank?
    raise ArgumentError, "content required" if content.blank?

    @tag = tag.to_s.freeze
    @priority = priority
    @content = content.freeze
    @position_hint = position_hint
    @builder_name = builder_name&.to_s&.freeze
  end

  def critical? = priority == :critical

  def to_h
    { tag:, priority:, position_hint:, builder_name:, content_length: content.length }
  end

  def freeze
    super
    self
  end
end
```

### 2.4.3 Builder Interface

A clean abstract interface. The builder's sole responsibility is to decide `applicable?` and return `Array<ContextSection>`.

```ruby
class ContextBuilders::Base
  attr_reader :session

  def initialize(session)
    @session = session
  end

  # @return [Array<ContextSection>] ordered list of sections
  def build
    raise NotImplementedError
  end

  # Whether this builder should run for the given session.
  # All discovery logic lives HERE — callers never pass flags.
  def applicable?
    true
  end

  # Human-readable builder name for traceability
  def name
    self.class.name.demodulize.underscore
  end

  private

  # Convenience: build a section with auto-populated builder_name
  def section(tag:, priority:, content:, position_hint: :middle)
    ContextSection.new(tag:, priority:, content:, position_hint:, builder_name: name)
  end

  # Session navigation helpers — builders use these, no raw association traversal
  def project       = session.project
  def step_run      = session.step_run
  def workflow_run  = step_run&.workflow_run
  def workflow      = workflow_run&.workflow
  def board_task    = workflow_run&.board_task
end
```

### 2.4.4 Constructor (Orchestrator)

**Single entry point:** `SessionContextConstructor.build(session)` — you pass any `TerminalSession` and get a ready context. All the discovery logic (workflow? board? agent?) is inside the builders.

```ruby
class SessionContextConstructor
  BUILDERS = [
    ContextBuilders::CriticalRules,      # Always first
    ContextBuilders::AixleBuilder,       # Aixle platform context
    ContextBuilders::AgentRole,          # Persona
    ContextBuilders::SessionInfo,        # Session metadata
    ContextBuilders::Workspace,          # Directory layout
    ContextBuilders::WorkflowContext,    # Workflow + step (if applicable)
    ContextBuilders::TrackerContext,     # Tracker event that started the run
    ContextBuilders::PullRequestContext, # Pull-request event that started the run
    ContextBuilders::WebhookContext,     # Webhook request that started the run
    ContextBuilders::BoardContext,       # Board task (if applicable)
    ContextBuilders::Tools,              # MCP servers, tools, shell tools
    ContextBuilders::Resources,          # Repos, assets, skills
    ContextBuilders::ConfigItems,        # Config items the agent may read
    ContextBuilders::BmadMethod,         # BMAD method sections (if enabled)
    ContextBuilders::OutputRules,        # Skipped for Aixle Builder sessions
    ContextBuilders::SessionCompletion   # Last: ties in the renderer's sort keep builder order
  ].freeze

  # Primary API — returns rendered XML-markdown string
  def self.build(session)
    new(session).build.render
  end

  # Full API — returns ContextResult with render + inspect + to_json
  def self.build_result(session)
    new(session).build
  end

  def initialize(session)
    @session = session
  end

  def build
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    builder_instances = BUILDERS.map { |klass| klass.new(@session) }
    applicable = builder_instances.select(&:applicable?)
    skipped = builder_instances.reject(&:applicable?)

    sections = applicable.flat_map(&:build).compact

    elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round(1)

    ContextResult.new(
      session: @session,
      sections:,
      applied_builders: applicable.map(&:name),
      skipped_builders: skipped.map(&:name),
      built_at: Time.current,
      build_time_ms: elapsed_ms
    )
  end
end
```

### 2.4.5 ContextResult — a single result with two faces

`ContextResult` — a value object that knows both how to render XML-markdown for the agent and how to provide JSON for traceability.

```ruby
class ContextResult
  attr_reader :session, :sections, :applied_builders, :skipped_builders,
              :built_at, :build_time_ms, :config_resolution

  def initialize(session:, sections:, applied_builders:, skipped_builders:, built_at:, build_time_ms:, config_resolution: nil)
    @session = session
    @sections = sections.freeze
    @applied_builders = applied_builders.freeze
    @skipped_builders = skipped_builders.freeze
    @built_at = built_at
    @build_time_ms = build_time_ms
    @config_resolution = config_resolution
  end

  # For agent context file — XML-markdown string
  def render
    ContextRenderer.render(@sections)
  end
  alias_method :to_s, :render

  # For traceability API / logs — full structured JSON
  def to_json_hash
    {
      session_id: session.id,
      session_type: detect_session_type,
      project_id: session.project_id,
      built_at: built_at.iso8601,
      build_time_ms:,
      total_content_length:,
      applied_builders:,
      skipped_builders:,
      sections: sections.map { |s| section_metadata(s) }
    }
  end

  def to_json(*args)
    to_json_hash.to_json(*args)
  end

  def total_content_length
    sections.sum { |s| s.content.length }
  end

  private

  def detect_session_type
    if session.step_run&.workflow_run&.board_task.present?
      "board_triggered"
    elsif session.step_run.present?
      "workflow_step"
    else
      "standalone"
    end
  end

  def section_metadata(section)
    {
      tag: section.tag,
      priority: section.priority,
      position_hint: section.position_hint,
      builder: section.builder_name,
      content_length: section.content.length
    }
  end
end
```

**Usage:**

```ruby
# Simple variant — a string for the context file
content = SessionContextConstructor.build(session)

# Full variant — a result object with both formats
result = SessionContextConstructor.build_result(session)
result.render              # → XML-markdown for the agent
result.to_json             # → JSON for traceability
result.total_content_length  # → 15200
result.applied_builders    # → ["critical_rules", "agent_role", "workflow_context", ...]
result.skipped_builders    # → ["board_context"]
```

## 2.5 Builders: Detail Design

### 2.5.1 CriticalRules Builder

Always first. Contains the rules that MUST NOT be violated.

```ruby
class ContextBuilders::CriticalRules < ContextBuilders::Base
  def build
    rules = []

    rules << mode_rules
    rules << language_rule if preferred_language.present?

    [
      ContextSection.new(
        tag: "critical-rules",
        priority: :critical,
        content: rules.compact.join("\n\n"),
        position_hint: :top
      )
    ]
  end

  private

  def mode_rules
    case session_mode
    when "non_interactive"
      <<~RULES
        ## Non-Interactive Mode

        This session runs WITHOUT human interaction. There is NO user to respond.

        - NEVER ask questions, request clarifications, or wait for input
        - NEVER present options and ask the user to choose
        - Make reasonable assumptions when details are missing
        - Save ALL results to the designated output directory
        - Write a summary of what was done and assumptions made
      RULES
    when "interactive"
      nil # No special rules for interactive mode
    end
  end

  def language_rule
    lang = SessionCompany.membership_for(session)&.preferred_agent_language
    return nil if lang.blank?
    "**Communication Language:** #{lang} — ALL communication with the user MUST be in this language."
  end
end
```

### 2.5.2 AgentRole Builder

```ruby
class ContextBuilders::AgentRole < ContextBuilders::Base
  def applicable?
    session.configured_agent.present?
  end

  def build
    agent = session.configured_agent
    [
      ContextSection.new(
        tag: "agent-role",
        priority: :important,
        content: agent.to_system_prompt,
        position_hint: :top
      )
    ]
  end
end
```

### 2.5.3 WorkflowContext Builder

The most complex builder. Replaces `WorkflowStepStrategy#build_workflow_prompt` (and the former `WorkflowContextAssembler`, since removed).

```ruby
class ContextBuilders::WorkflowContext < ContextBuilders::Base
  def applicable?
    session.step_run.present?
  end

  def build
    sections = []
    sections << workflow_overview_section
    sections << trigger_message_section if trigger_message.present? # chat-triggered runs
    sections << current_step_section
    sections << earlier_files_section if earlier_files.any?         # files earlier steps wrote
    sections << sub_steps_section if sub_steps.any?
    sections << previous_steps_section if completed_step_runs.any?
    sections
  end

  private

  def workflow_overview_section
    ContextSection.new(
      tag: "workflow-context",
      priority: :important,
      content: build_workflow_overview,
      position_hint: :top
    )
  end

  def current_step_section
    ContextSection.new(
      tag: "current-step",
      priority: :critical,
      content: build_current_step,
      position_hint: :middle
    )
  end

  def sub_steps_section
    ContextSection.new(
      tag: "sub-steps",
      priority: :important,
      content: build_sub_steps,
      position_hint: :middle
    )
  end

  def previous_steps_section
    ContextSection.new(
      tag: "previous-steps",
      priority: :info,
      content: build_previous_steps,
      position_hint: :middle
    )
  end

  def build_workflow_overview
    <<~MD
      ## Workflow: #{workflow.name}

      #{workflow.description}

      **Mode:** #{workflow_run.mode} | **Run:** #{workflow_run.id}
      **Step #{step.position} of #{workflow.steps.count}**
    MD
  end

  def build_current_step
    lines = []
    lines << "## Step: #{step.name}"
    lines << ""
    lines << step.description if step.description.present?
    lines << ""
    lines << "### Instructions"
    lines << ""
    lines << step.instructions if step.instructions.present?
    lines.join("\n")
  end

  def build_sub_steps
    lines = ["## Sub-Steps Checklist"]
    lines << ""

    sub_step_runs = step_run.sub_step_runs.includes(:sub_step).index_by(&:sub_step_id)

    sub_steps.each do |ss|
      ssr = sub_step_runs[ss.id]
      status = ssr ? ssr.state : "pending"
      icon = status_icon(status)
      id_ref = ssr ? " `id: #{ssr.id}`" : ""

      line = "#{ss.position}. #{icon} **#{ss.name}**#{id_ref} [#{status}]"
      line += " — #{ss.description}" if ss.description.present?
      lines << line

      if ssr&.note.present?
        lines << "   → #{ssr.note.truncate(200)}"
      end
      if ssr&.data.present?
        lines << "   → data: #{ssr.data.to_json.truncate(300)}"
      end
    end

    lines << ""
    lines << "Track progress: call `mark_sub_step` with the sub-step `id` shown above."
    lines << "Mark `in_progress` when starting, `completed` when done."
    lines << ""
    lines << "**IMPORTANT:** Do NOT mark the last sub-step `completed` until ALL work is done — including writing output files. Marking the last sub-step completed triggers session termination."
    lines.join("\n")
  end

  def build_previous_steps
    lines = ["## Previous Steps"]
    lines << ""

    completed_step_runs.each do |sr|
      icon = sr.state == "completed" ? "✅" : "⏭️"
      lines << "### Step #{sr.step.position}: #{sr.step.name} #{icon}"

      if sr.step_note.present?
        lines << "Note: #{sr.step_note.truncate(500)}"
      end

      sr.sub_step_runs.where(state: "completed").includes(:sub_step).each do |ssr|
        next unless ssr.note.present? || ssr.data.present?
        parts = ["- #{ssr.sub_step.name}"]
        parts << ": #{ssr.note.truncate(150)}" if ssr.note.present?
        lines << parts.join
        if ssr.data.present?
          lines << "  data: #{ssr.data.to_json.truncate(200)}"
        end
      end
      lines << ""
    end

    lines.join("\n")
  end

  # Helpers

  def step_run     = session.step_run
  def workflow_run  = step_run.workflow_run
  def workflow      = workflow_run.workflow
  def step          = step_run.step
  def sub_steps     = @sub_steps ||= step.sub_steps.order(:position)

  def completed_step_runs
    @completed_step_runs ||= workflow_run.step_runs
      .includes(step: :sub_steps, sub_step_runs: :sub_step)
      .where.not(id: step_run.id)
      .where(state: %w[completed skipped])
      .joins(:step).order("steps.position ASC")
  end

  def status_icon(status)
    { "completed" => "✅", "in_progress" => "🔄", "skipped" => "⏭️" }.fetch(status, "⬜")
  end
end
```

No section lists the workflow tools. A step note, shown to later steps in `<previous-steps>`, comes from the
`note` param of `finish_session` / `fail_session`.

### 2.5.4 BoardContext Builder

A new builder — injects board/task context if the session is linked to a board.

```ruby
class ContextBuilders::BoardContext < ContextBuilders::Base
  def applicable?
    board_task.present?
  end

  def build
    [
      ContextSection.new(
        tag: "board-context",
        priority: :important,
        content: build_board_context,
        position_hint: :top
      )
    ]
  end

  private

  def build_board_context
    task = board_task
    board = task.board
    column = task.board_column

    lines = []
    lines << "## Board Task Context"
    lines << ""
    lines << "You are working on a specific task from the project board."
    lines << ""
    lines << "- **Board:** #{board.name}"
    lines << "- **Task:** #{task.title} (id: #{task.id})"
    lines << "- **Column:** #{column.name}" if column
    lines << "- **Priority:** #{task.priority}" if task.respond_to?(:priority) && task.priority.present?
    lines << "- **Description:** #{task.description.truncate(500)}" if task.description.present?

    if task.tags.present?
      lines << "- **Tags:** #{task.tags.join(', ')}"
    end

    # Comments are never inlined: the agent reads them with board_get_comments
    lines << ""
    lines << "The task's comments are not repeated here: read them with `board_get_comments`."
    lines.join("\n")
  end

  def board_task
    @board_task ||= session.step_run&.workflow_run&.board_task
  end
end
```

### 2.5.5 Tools Builder

```ruby
class ContextBuilders::Tools < ContextBuilders::Base
  def build
    sections = []
    sections << shell_tools_section
    sections << mcp_servers_section if mcp_servers.any?
    sections << custom_tools_section if custom_tools.any?
    sections
  end

  private

  def shell_tools_section
    ContextSection.new(
      tag: "shell-tools",
      priority: :info,
      content: build_shell_tools,
      position_hint: :bottom
    )
  end

  def mcp_servers_section
    ContextSection.new(
      tag: "mcp-servers",
      priority: :info,
      content: build_mcp_descriptions,
      position_hint: :bottom
    )
  end

  def custom_tools_section
    ContextSection.new(
      tag: "custom-tools",
      priority: :info,
      content: build_tool_descriptions,
      position_hint: :bottom
    )
  end

  # ... (existing implementation from SessionContextService)
end
```

### 2.5.6 Resources Builder

```ruby
class ContextBuilders::Resources < ContextBuilders::Base
  def build
    sections = []
    sections << repositories_section if session.repository_ids.present?
    sections << assets_section if has_input_assets?
    sections << skills_section if session.skill_ids.present?
    sections
  end
  # ...
end
```

### 2.5.7 OutputRules Builder

At the bottom. Repeats the critical rules (sandwich pattern — the key points at the beginning AND at the end).
Skipped for Aixle Builder sessions, whose deliverable is configuration made through tools, not files. Below it,
in the `:footer` position, a non-interactive session gets one more critical section from
`ContextBuilders::SessionCompletion`: `<session-completion>`, the mandate to end with `finish_session` or
`fail_session`, so it is the last thing the agent reads.

```ruby
class ContextBuilders::OutputRules < ContextBuilders::Base
  def applicable?
    !session.aixle_builder?
  end

  def build
    [
      ContextSection.new(
        tag: "output-rules",
        priority: :critical,
        content: build_output_rules,
        position_hint: :bottom
      )
    ]
  end

  private

  def build_output_rules
    lines = ["## Output Rules"]
    lines << ""
    lines << "- Save ALL results and deliverables to `/workspace/outputs/`"
    lines << "- Files in `/workspace/assets/` are READ-ONLY — copy to outputs before editing"
    lines << "- Use all available MCP servers and tools"
    lines << "- Write clean, production-quality code following project conventions"

    if workflow_step?
      lines << "- Marking the last sub-step `completed` triggers session termination — ensure all files are saved first"
    end

    lines.join("\n")
  end
end
```

## 2.6 Renderer: XML-Markdown Format

### 2.6.1 Output Format

The renderer takes `Array<ContextSection>` and renders it into an XML-Markdown hybrid:

```ruby
class ContextRenderer
  PRIORITY_ORDER = { critical: 0, important: 1, info: 2 }.freeze
  POSITION_ORDER = { top: 0, middle: 1, bottom: 2, footer: 3 }.freeze

  def self.render(sections)
    # sort_by is not stable: the index tiebreak keeps builder order for equal pairs
    sorted = sections.each_with_index.sort_by do |s, i|
      [POSITION_ORDER[s.position_hint], PRIORITY_ORDER[s.priority], i]
    end

    parts = sorted.map { |s, _i| render_section(s) }
    parts.join("\n\n")
  end

  def self.render_section(section)
    <<~XML
      <#{section.tag} priority="#{section.priority}">

      #{section.content.strip}

      </#{section.tag}>
    XML
  end
end
```

### 2.6.2 Example Output

Here is what the assembled context looks like for a workflow step session with a board task:

```xml
<critical-rules priority="critical">

## Non-Interactive Mode

This session runs WITHOUT human interaction. There is NO user to respond.

- NEVER ask questions, request clarifications, or wait for input
- NEVER present options and ask the user to choose
- Make reasonable assumptions when details are missing
- Save ALL results to the designated output directory

**Communication Language:** Russian — ALL communication with the user MUST be in this language.

</critical-rules>

<agent-role priority="important">

## Your Role

You are the **Architect** — a senior software architect specializing in system design.

**Communication Style:** Direct, structured, decision-oriented.

**Principles:**
- Always consider trade-offs explicitly
- Prefer boring technology unless there's a strong reason
- Document decisions with rationale

</agent-role>

<board-context priority="important">

## Board Task Context

You are working on a specific task from the project board.

- **Board:** Sprint 12
- **Task:** Implement user authentication (id: 42)
- **Column:** In Progress
- **Priority:** high
- **Description:** Add JWT-based authentication with refresh tokens...

The task's comments are not repeated here: read them with `board_get_comments`.

</board-context>

<workflow-context priority="important">

## Workflow: Product Planning (Greenfield)

Full product planning from brainstorming to readiness check.

**Mode:** mixed | **Run:** run_abc123
**Step 3 of 7**

</workflow-context>

<current-step priority="critical">

## Step: Create Architecture

Design the system architecture based on PRD and product brief.

### Instructions

Analyze the PRD and make critical architectural decisions. Start with technology
choices, then define data model, API structure, and deployment topology.
Focus on decisions that are hard to change later.

</current-step>

<sub-steps priority="important">

## Sub-Steps Checklist

1. ✅ **Context Analysis** `id: 101` [completed]
   → Loaded PRD, identified 12 FRs and 8 NFRs
2. ✅ **Starter Template** `id: 102` [completed]
   → Selected Rails + React monorepo
   → data: {"framework":"Rails 7.2","frontend":"React 18"}
3. 🔄 **Core Decisions** `id: 103` [in_progress]
4. ⬜ **Implementation Patterns** `id: 104` [pending]
5. ⬜ **Project Structure** `id: 105` [pending]
6. ⬜ **Validation** `id: 106` [pending]

Track progress: call `mark_sub_step` with the sub-step `id` shown above.
Mark `in_progress` when starting, `completed` when done.

**IMPORTANT:** Do NOT mark the last sub-step `completed` until ALL work is done — including writing output files. Marking the last sub-step completed triggers session termination.

</sub-steps>

<previous-steps priority="info">

## Previous Steps

### Step 1: Brainstorming ⏭️
### Step 2: Create Product Brief ✅
Note: Defined B2B SaaS platform for developer teams
- Vision: Core vision statement established
- Users: 3 primary personas identified

</previous-steps>

<session-context priority="info">

## Session Context

- **Session ID:** sess_xyz789
- **Agent Runtime:** claude_code
- **Mode:** non_interactive
- **Project:** Aixle

</session-context>

<workspace priority="important">

## Workspace Layout

Your working directory is `/workspace`.

- **`/workspace/outputs/`** — Put all results here. Contents will be collected after the session.
- **`/workspace/assets/`** — Read-only reference documents. Do NOT modify.
- **`/workspace/repo/`** — Code repositories. See "Available Repositories" for details.

</workspace>

<available-resources priority="info">

## Available Repositories

| ID | Repository | Path | Branch |
|---|---|---|---|
| 5 | acme/backend | /workspace/repo/backend | main |

## Input Assets (pre-loaded in /workspace/assets/)

- **PRD.md** (id: 12) → `/workspace/assets/PRD.md`
- **product-brief.md** (id: 11) → `/workspace/assets/product-brief.md`

</available-resources>

<mcp-servers priority="info">

## Available MCP Servers

### aixle-tools
Internal tools server. Call tools via MCP — use `tools/list` to see available tools.

### context7
Documentation lookup. Retrieve up-to-date docs for any library.

</mcp-servers>

<custom-tools priority="info">

## Available Tools

These tools are provided via the **aixle-tools** MCP server.

### cloc_analysis ⚡ app
Count lines of code by language — Returns: direct result
Parameters: repository_id (integer)

### security_scan ⏳ container
Run security analysis on repository — Returns: execution ID → use read_tool_result
Parameters: repository_id (integer), scan_type (string)

</custom-tools>

<shell-tools priority="info">

## Available Shell Tools

| Tool | Description | Example |
|------|-------------|---------|
| `tree` | Directory structure | `tree -d -L 2` |
| `cloc` | Lines of code | `cloc .` |
| `rg` | Fast code search | `rg 'TODO' --type ruby` |
| `fd` | Fast file finder | `fd -e rb` |
| `jq` | JSON processor | `jq '.dependencies' package.json` |
| `git` | Version control | `git log --oneline -20` |

</shell-tools>

<output-rules priority="critical">

## Output Rules

- Save ALL results and deliverables to `/workspace/outputs/`
- Files in `/workspace/assets/` are READ-ONLY — copy to outputs before editing
- Use all available MCP servers and tools
- Write clean, production-quality code following project conventions
- Marking the last sub-step `completed` triggers session termination — ensure all files are saved first

</output-rules>

<session-completion priority="critical">

## MANDATORY: how this session ends

This session does NOT end when you stop writing. It ends ONLY when you call
one of these two tools:

- **`finish_session`** — the objective is FULLY met and every deliverable
  exists on disk. Optional `note`: a short summary of what you produced.
- **`fail_session`** — the objective cannot be met. Required `reason`,
  optional `note`.

…

</session-completion>
```

## 2.7 Session Type Matrix

Which builders run for which types of sessions:

| Builder | Standalone | Workflow Step | System (internal tool) | Board-triggered |
|---------|-----------|--------------|----------------------|-----------------|
| CriticalRules | ✅ | ✅ | ✅ (minimal) | ✅ |
| AgentRole | ✅ (if agent) | ✅ (from step.agent) | ❌ | ✅ |
| SessionInfo | ✅ | ✅ | ✅ | ✅ |
| Workspace | ✅ | ✅ | ❌ | ✅ |
| WorkflowContext | ❌ | ✅ | ❌ | ✅ (if from workflow) |
| TrackerContext / PullRequestContext / WebhookContext | ❌ | ✅ (if that trigger started the run) | ❌ | ✅ (if that trigger started the run) |
| BoardContext | ❌ | ✅ (if board_task) | ❌ | ✅ |
| Tools | ✅ | ✅ | ✅ (minimal) | ✅ |
| Resources | ✅ | ✅ | ❌ | ✅ |
| ConfigItems | ✅ (if any attached) | ✅ (if any attached) | ❌ | ✅ (if any attached) |
| OutputRules | ✅ | ✅ | ❌ | ✅ |
| SessionCompletion | ✅ (if non-interactive) | ✅ (if non-interactive) | ❌ | ✅ (if non-interactive) |

AixleBuilder runs only for Aixle Builder sessions, which skip OutputRules; BmadMethod runs when BMAD is
enabled and its install did not fail.

## 2.8 Integration Plan

### 2.8.1 Where the Constructor Fits

```
Before (replaced by the build):
  AgentSessionStrategy#before_exec
    → SessionContextService.assemble_session_context
        → build_context_content (markdown)
        → inject_context_file

  WorkflowStepStrategy#build_env_vars
    → build_workflow_prompt (separate markdown in AGENT_PROMPT)

After (built):
  AgentSessionStrategy#before_exec
    → SessionContextService.assemble_session_context
        → SessionContextConstructor.build(session)     ← NEW: unified pipeline
        → inject_context_file (with XML-structured output)

  WorkflowStepStrategy#build_env_vars
    → agent_prompt = step instructions, rendered        ← simplified, context is in file
```

### 2.8.2 Context File vs Prompt File Split

| Destination | What goes there | Why |
|-------------|----------------|-----|
| Context file (CLAUDE.md etc.) | Everything from Constructor | Persistent, visible to agent throughout session |
| Prompt file (`/tmp/.aixle-prompt`) | Only the user's initial prompt (for non-interactive) or step instructions (for workflow) | This is the "task" — what to do, not how to behave |

Key principle: **Context file = who you are + what you know + the rules. The prompt = what to do.**

A non-interactive session's prompt is written to `AgentSessionStrategy::PROMPT_PATH` (`/tmp/.aixle-prompt`,
mode 0600, owned by the agent's uid), and the CLI gets it as `"$(cat /tmp/.aixle-prompt)"` (Cursor CLI instead has
it pasted into its prompt box once it has listed its Flow tools; see [workflows](../architecture/workflows.md)). It is not an
environment variable: that would be part of the pod spec, readable by anyone who can read the Kubernetes API,
and every process in the container would inherit it. `WorkflowStepStrategy#agent_prompt` supplies a step's
rendered instructions as that prompt.

### 2.8.3 Migration Path

1. **Phase 1:** ✅ Done — Create `SessionContextConstructor` and builders, output same markdown (no XML yet)
2. **Phase 2:** ✅ Done — Switch `SessionContextService#build_context_content` to use Constructor
3. **Phase 3:** ✅ Done — Add XML tags to renderer
4. **Phase 4:** ✅ Done — Move workflow context from `WorkflowStepStrategy` to `WorkflowContextBuilder`
5. **Phase 5:** ✅ Done — Add `BoardContextBuilder`
6. **Phase 6:** ✅ Done — `WorkflowContextAssembler` has been deleted; clean up `WorkflowStepStrategy`

## 2.9 Token Budget Considerations

XML tags add ~2-5% overhead to the context size. This is acceptable, given:

- Average context: 2000-4000 tokens
- XML overhead: ~100-200 tokens
- Benefit: significantly better instruction following

### 2.9.1 Section Compression for Large Contexts

If the rendered context exceeds the budget (`Settings.context.token_budget`, default 6000 tokens, estimated
at 4 characters per token), `ContextRenderer` compresses one section:

1. **Previous steps** — drop the `→ data:` lines and truncate other `→` lines to 100 characters

Nothing else is compressed. Board comments are never inlined (the board context points the agent at
`board_get_comments`), and tool and skill descriptions are not shortened. Critical sections are never
touched. The before/after estimates, the budget and the compressed tags are reported under `rendering` in
`ContextResult#to_json_hash`.

## 2.10 Validation & Testing

### 2.10.1 Builder Tests

Each builder is tested in isolation:

```ruby
class ContextBuilders::WorkflowContextTest < ActiveSupport::TestCase
  test "applicable? returns false for standalone sessions" do
    session = create(:terminal_session, :standalone)
    builder = ContextBuilders::WorkflowContext.new(session)
    assert_not builder.applicable?
  end

  test "builds correct sections for workflow step" do
    session = create(:terminal_session, :workflow_step)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    assert sections.any? { |s| s.tag == "current-step" && s.priority == :critical }
    assert sections.any? { |s| s.tag == "workflow-context" }
  end
end
```

### 2.10.2 Integration Tests

```ruby
class SessionContextConstructorTest < ActiveSupport::TestCase
  test "standalone session produces base sections only" do
    session = create(:terminal_session, :standalone)
    output = SessionContextConstructor.build(session)

    assert_includes output, "<critical-rules"
    assert_includes output, "<output-rules"
    assert_not_includes output, "<workflow-context"
    assert_not_includes output, "<board-context"
  end

  test "workflow step session includes all context layers" do
    session = create(:terminal_session, :workflow_step, :with_board_task)
    output = SessionContextConstructor.build(session)

    assert_includes output, "<critical-rules"
    assert_includes output, "<workflow-context"
    assert_includes output, "<current-step"
    assert_includes output, "<board-context"
    assert_includes output, "<output-rules"
  end
end
```

### 2.10.3 XML Validation

```ruby
class ContextRendererTest < ActiveSupport::TestCase
  test "all sections have matching open/close tags" do
    sections = [
      ContextSection.new(tag: "test", priority: :critical, content: "hello", position_hint: :top)
    ]
    output = ContextRenderer.render(sections)

    assert_match /<test priority="critical">/, output
    assert_match /<\/test>/, output
  end

  test "critical sections appear before info sections" do
    # ...
  end
end
```

## 2.11 JSON Traceability Interface

### 2.11.1 Why

For debugging, auditing, and a future UI, we need to see exactly what the Constructor assembled for a specific session. Not just the final text, but **structured metadata**: which builders fired, which did not, how many tokens each section used, and whether compression occurred.

### 2.11.2 API Endpoint

> **Status: not yet implemented.** No `context_debug` route or controller
> exists today. The metadata below is produced by `ContextResult#to_json_hash`
> and persisted to `terminal_sessions.context_metadata` (JSONB, which does
> exist); a debug endpoint like the one sketched here is still a proposal.

Proposed shape:

```
GET /api/v1/company/terminal_sessions/:id/context_debug   # NOT IMPLEMENTED
```

**Response (JSON):**

```json
{
  "session_id": 42,
  "session_type": "workflow_step",
  "project_id": 7,
  "built_at": "2026-02-28T14:30:00Z",
  "build_time_ms": 12.3,
  "total_content_length": 15200,
  "applied_builders": [
    "critical_rules",
    "agent_role",
    "session_info",
    "workspace",
    "workflow_context",
    "tools",
    "resources",
    "output_rules"
  ],
  "skipped_builders": [
    "board_context"
  ],
  "sections": [
    {
      "tag": "critical-rules",
      "priority": "critical",
      "position_hint": "top",
      "builder": "critical_rules",
      "content_length": 580
    },
    {
      "tag": "agent-role",
      "priority": "important",
      "position_hint": "top",
      "builder": "agent_role",
      "content_length": 840
    },
    {
      "tag": "current-step",
      "priority": "critical",
      "position_hint": "middle",
      "builder": "workflow_context",
      "content_length": 2080
    }
  ]
}
```

### 2.11.3 Integration

```ruby
# In SessionContextService#inject_context_file — save the metadata
def inject_context_file(container_id, session)
  result = SessionContextConstructor.build_result(session)

  # Write the context into the container
  write_file(container_id, expanded_path, result.render, uid)

  # Save metadata for traceability
  session.update_column(:context_metadata, result.to_json_hash)
end
```

Metadata is stored in `terminal_sessions.context_metadata` (JSONB, nullable) — one migration is added, one column.

### 2.11.4 Usage

- **Debug UI:** a "Context" tab on the session page with a table of sections, token counts, builder info
- **Logs:** `Rails.logger.info("[SessionContext] #{result.to_json}")` — structured logging
- **Monitoring:** alert if `build_time_ms > 100` or `total_estimated_tokens > 8000`
- **Testing:** `assert_equal ["critical_rules", "agent_role", "output_rules"], result.applied_builders`

## 2.12 Clean Interface Design Principles

### 2.12.1 Session-Centric API

The entire API is built around a single argument — `TerminalSession`. The calling code **never** decides which session type it is dealing with. The builders detect the context themselves:

```ruby
# ✅ CORRECT — the calling code does not know the details
content = SessionContextConstructor.build(session)

# ❌ INCORRECT — leaking implementation details
if session.step_run.present?
  content = build_workflow_context(session) + build_base_context(session)
else
  content = build_base_context(session)
end
```

### 2.12.2 Navigation Helpers in the Base Builder

Builders do not reach directly into associations. Instead of `session.step_run.workflow_run.workflow.name` they use helpers from Base:

```ruby
class ContextBuilders::Base
  private

  def project       = session.project
  def step_run      = session.step_run
  def workflow_run  = step_run&.workflow_run
  def workflow      = workflow_run&.workflow
  def board_task    = workflow_run&.board_task
  def step          = step_run&.step
end
```

### 2.12.3 Builder Self-Description

Each builder is self-contained. Looking at the file, you immediately see:
- When it fires (`applicable?`)
- What it generates (which tags, priorities)
- Where it gets its data

```ruby
class ContextBuilders::BoardContext < ContextBuilders::Base
  # Fires only if the session is tied to a board task
  def applicable?
    board_task.present?
  end

  def build
    [
      section(
        tag: "board-context",
        priority: :important,
        position_hint: :top,
        content: build_board_context
      )
    ]
  end

  private

  def build_board_context
    # ...pure logic, no "do we even have a board_task" conditions
    # applicable? already guaranteed it
  end
end
```

### 2.12.4 Convenience Method: `section(...)`

Instead of manually creating `ContextSection.new(tag:, priority:, content:, position_hint:, builder_name: name)` every time — the `section(...)` helper in Base:

```ruby
# Instead of:
ContextSection.new(tag: "board-context", priority: :important, content: text, position_hint: :top, builder_name: "board_context")

# We write:
section(tag: "board-context", priority: :important, content: text, position_hint: :top)
```

`builder_name` is filled in automatically.

## 2.13 Open Questions

| # | Question | Leaning |
|---|----------|---------|
| 1 | Is a `<critical-rules>` sandwich needed (duplication at the end)? | Yes — the LLM remembers the beginning and end better, the "middle gets lost" |
| 2 | XML tags or `===== CRITICAL: ... =====` markers? | XML — more structural, less ambiguity, parses better |
| 3 | A separate AGENT_PROMPT for the workflow or everything in the context file? | Separate — context file = role/rules, the prompt file = task (§2.8.2) |
| 4 | Are nested tags needed (`<workflow><step>...</step></workflow>`)? | No — flat structure is simpler, the LLM does not get lost in nesting |
| 5 | Is a `priority` attribute needed or is the position in the document enough? | Both — priority for validation/tests, position for LLM attention |
| 6 | Custom instructions from the user — where? | A separate builder, priority=important, position=middle |
| 7 | Should rendered content be stored in `context_metadata`? | No — metadata only. The content can be rebuilt from the session |
| 8 | Is an admin UI needed for context debug? | Yes, but post-MVP — for the first iteration an API endpoint is enough |

---

_Merged from `session-config-cascade.md` and `session-context-constructor.md` (both 2026-02-28). Config-cascade content current as of 2026-02-28; context-constructor content updated 2026-02-28 — added ContextResult, JSON traceability, clean interface design._

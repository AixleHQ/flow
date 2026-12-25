# frozen_string_literal: true

module Tools
  # Everything the personal MCP server says about itself: the `instructions`
  # a client receives when it connects, the four guides served as skills, the
  # tool catalog, and the platform reference served as a resource.
  #
  # Split from PersonalMCPRequestHandler so that file stays wiring. The
  # division of labour between the surfaces:
  #
  # - `INSTRUCTIONS` — in the client's context on every connection, so it holds
  #   only what a caller must know BEFORE its first call: the entity shape, the
  #   rules that prevent damage, and where the rest lives.
  # - skills (SEP-2640) — the guides for the model, which it loads on demand.
  #   Prompts (PersonalMCPPrompts) are commands a person runs: the model has no
  #   way to call one, and Codex never lists them.
  # - the reference resource — the full domain model, read when a guide isn't
  #   enough. Not inlined into a guide: it is ~500 lines, half of them about
  #   the in-container session runtime a personal-token caller never sees.
  module PersonalMCPGuides
    REFERENCE_PATH = "references/aixle-system-reference.md"
    REFERENCE_URI = "aixle://reference/system"

    # A skill's `name` is its directory in the URI, and `guide` the method whose
    # text is its body (the Aixle Builder's `workflow-guides.md` reads the same methods).
    SKILLS = [
      { name: "setup-project", guide: :setup_project,
        description: "Take an Aixle project from nothing to a running workflow: company and project, " \
                     "integrations, repositories, config items, tools, skills and MCP servers, agents, " \
                     "the board, then the workflow and its trigger. Load it when the user wants a new " \
                     "project set up, or asks what a project needs before its first run." },
      { name: "build-workflow", guide: :build_workflow,
        description: "Build or change an Aixle workflow: the concepts, the order to call the workflow " \
                     "tools, steps and sub-steps, triggers, drafts for a workflow already in use, and " \
                     "running and inspecting runs. Load it before creating a workflow or reshaping one." },
      { name: "author-step", guide: :author_step,
        description: "Write an Aixle workflow step an agent can actually run: instructions, agent and " \
                     "runtime, tools, skills and MCP servers, dependencies, sub-steps, unattended runs. " \
                     "Load it before creating a step or rewriting one's instructions or wiring." },
      { name: "publish-template", guide: :publish_template,
        description: "Turn a working Aixle project, or some of its resources, into a template for the " \
                     "company's, an agency's or the public catalog: choose the catalog with the user, " \
                     "preview and confirm, or make it portable and open the pull request. Load it when " \
                     "the user wants to publish or share a setup as a template." }
    ].freeze

    INSTRUCTIONS = <<~TEXT
      Aixle runs business processes as workflows: ordered steps executed by AI
      agents in containers, launched by hand or by a trigger. This server is
      your personal Aixle account — every call runs as you, with your own
      permissions, across every company you belong to. There is no "current
      project": nearly every tool takes an explicit `project_id`, and every id
      comes from a list tool. Guides for longer tasks are skill resources,
      listed at the end.

      The shape of the world:

        Company -> Projects. A project owns its boards (columns + tasks), its
        workflows (steps -> sub-steps), and the resources steps draw on: agents,
        tools, skills, MCP servers, repositories, config items, assets. All of
        them belong to one project — only assets can also be company-wide — so
        an id from one project never works in another.

        Runners are where a step's session runs, a company's or a project's
        own: `list_runners` gives the ids, and a step takes one as `runner_id`.
        Runner tools take one of `project_id` and `company_id`, never both.

      How to work here:

      - Start from `list_companies` / `list_projects`. Every id you pass comes
        from a list tool — never invent one, never carry an id across projects.
      - People name a board task by its number on the board: `#12`, or the
        `?n=12` in a board link. Pass it as `task_number` — every task tool
        takes one. A task's `id` appears nowhere in the UI, so never ask a
        person for it.
      - Columns and tasks belong to the project; its boards show them.
      - Read before you write: `get_workflow`, `get_workflow_step`, `get_agent`,
        `get_skill`, `get_mcp_server`. `get_workflow` carries step instructions
        in full; `get_workflow_step` adds one step's remaining wiring.
      - Every id list on an update (`tool_ids`, `skill_ids`, `mcp_server_ids`,
        `depends_on_step_ids`, the workflow's `base_*` lists) REPLACES the
        current one. Read the current value first, then send the whole list.
      - Ask the user before anything destructive: every `delete_*`,
        `uninstall_skill`, `cancel_workflow_run`, `skip_step_run`, `stop_session`,
        `revoke_runner`, `revoke_runner_environment`.
      - A run that has gone quiet: `list_sessions` finds the session, then
        `get_session_log` shows its terminal tail, how long it has been silent
        (`idle_seconds`) and whether it hit a provider quota. Long silence is
        not proof of a hang — an agent thinking, or waiting on a slow tool, also
        looks silent. To put a board task's automation back to the start:
        `stop_session` on what is stuck, then `trigger_task_workflow` (its
        `force` does the cancel for you).
      - Secrets never travel over this server. Config item values are
        write-only and come back masked, MCP header/env values are never
        returned, and integrations are connected by the user in the browser
        (`get_integration_setup_url`). A page's password is the exception: the
        page tools return it, as the page's settings in Flow show it, for the
        user to share. A runner machine's registration token is minted in
        the browser, never returned here.
      - Installing from a public catalog (`install_connector`, `install_skill`)
        puts third-party code or prompt text into a project. Read the entry
        first (`get_connector`, `get_registry_skill`) and confirm with the user.
      - "Not allowed" means your role lacks that permission in that project.
        Retrying will not help — tell the user what needs granting.

      Guides — read the one that fits before you start the task (each is a
      resource, and a skill where your client supports skills):

      - `skill://setup-project/SKILL.md` — a new project, from nothing to a
        running workflow.
      - `skill://build-workflow/SKILL.md` — before creating or changing a
        workflow: the order to call the workflow tools, triggers, drafts.
      - `skill://author-step/SKILL.md` — before writing or rewriting a step.
      - `skill://publish-template/SKILL.md` — turning a working project, or
        some of its resources, into a template for a catalog.
      - `#{REFERENCE_URI}` — the full platform reference: entities, scoping,
        and the container a step runs in.
    TEXT

    # Tag -> how the tool catalog presents that slice of the registry. The tags
    # come from the tool definitions themselves, so a new tool joins its group
    # with no edit here.
    CATALOG_GROUPS = [
      { tag: :account, title: "Account & projects",
        blurb: "Where every flow starts — these return the ids the other tools take." },
      { tag: :integrations, title: "Integrations",
        blurb: "Connection status, and the browser URL where the user connects one. " \
               "Credentials are never handled over MCP." },
      { tag: :resources, title: "Project resources",
        blurb: "What a workflow step can be given: agents, tools, skills, MCP servers, " \
               "repositories, config items, assets — plus the public catalogs to install from." },
      { tag: :board, title: "Board",
        blurb: "Boards, columns and tasks. A new project has no board until `setup_board` creates one, " \
               "and moving a card is what fires a column trigger." },
      { tag: :templates, title: "Templates",
        blurb: "Ready-made connectors, boards, workflows and projects from the reviewed public catalog and " \
               "your companies' own, and turning a working setup into a template for one of them." },
      { tag: :runners, title: "Runners",
        blurb: "The machine pools and Coder environments a step's session runs on: what exists, its health, " \
               "and creating, changing and retiring one, with the company's and the project's rules. " \
               "Revoking and deleting end running sessions. A machine's registration token is never " \
               "returned; the user gets it in the browser." },
      { tag: :workflows, title: "Workflows & runs",
        blurb: "Define workflows and their steps, attach triggers, then start runs and " \
               "diagnose them." },
      { tag: :sessions, title: "Agent sessions",
        blurb: "The containers a run actually executes in: what they are printing right now, " \
               "how long they have been silent, and how to stop one." },
      { tag: :reviews, title: "Pages & reviews",
        blurb: "A project's pages: making one, publishing its next version and changing its settings (these " \
               "return the page's password), the page lists of workflows and steps, and pages opened for " \
               "feedback: what waits for your review, the feedback so far, and submitting yours. Your " \
               "verdict on a review an automatic step opened closes it and moves its task to the column the " \
               "step named, or runs its column's workflow again." }
    ].freeze

    class << self
      def skill_uri(name)
        "skill://#{name}/SKILL.md"
      end

      # The description is written JSON-quoted, which YAML reads as the same
      # string, so the frontmatter parses back to exactly what `skills/list`
      # reports for it.
      def skill_markdown(skill)
        "---\nname: #{skill[:name]}\ndescription: #{skill[:description].to_json}\n---\n\n" +
          public_send(skill[:guide])
      end

      def system_reference
        path = Rails.root.join(REFERENCE_PATH)
        return "(Aixle system reference is unavailable in this environment.)" unless path.exist?

        path.read
      end

      # Generated from the live registry: adding a tool updates the catalog,
      # and a tool that carries no known tag still shows up (under "Other")
      # rather than silently vanishing from the map. `defs` is what the caller
      # is actually serving — a user who has switched tools off must not be
      # handed a catalog advertising them.
      def tool_catalog(defs = Registry.for_audience(:user))
        sections = catalog_sections(defs)

        <<~TEXT
          # Aixle tools on this server

          Every tool your token can call, grouped by area, one line each —
          generated from the live registry. Full parameter schemas are in
          `tools/list`; the flows these tools serve are in the guides
          `#{skill_uri('setup-project')}`, `#{skill_uri('build-workflow')}` and
          `#{skill_uri('author-step')}`.

          #{sections.join("\n").rstrip}

          Two rules worth repeating, because they are what usually goes wrong:
          read a workflow step before editing it, and remember that an id list
          on an update replaces the current one wholesale.
        TEXT
      end

      def catalog_sections(defs)
        known = CATALOG_GROUPS.map { |g| g[:tag] }
        sections = CATALOG_GROUPS.filter_map do |group|
          section(group[:title], group[:blurb], defs.select { |d| d.tags.include?(group[:tag]) })
        end
        sections << section("Other", nil, defs.reject { |d| d.tags.intersect?(known) })
        sections.compact
      end

      def publish_template
        <<~GUIDE
          # Publishing a working setup as a template

          `publish_template` makes a template from resources of one project, for one of
          three catalogs:

          - **community** — the public catalog, the repository
            #{Templates::RepositoryClient::REPOSITORY} (branch `#{Templates::RepositoryClient::BRANCH}`).
            It is published by a pull request the Flow maintainers review; every Flow
            installation mirrors the repository within the hour after merge. Flow never
            writes to the repository: the tool returns the package and you open the pull
            request with the user's own GitHub access.
          - **company** — everyone in the project's company sees it and can install it into
            the company's projects. Flow stores it; nobody reviews it.
          - **agency** — the staff of an agency the user administers, who install it in the
            agency's clients. Flow stores it.

          ## 1. Choose the catalog and what goes in

          Call `publish_template` with only `project_id`: it lists the catalogs this project
          can publish to. **Ask the user which one. Never choose for them** — a company
          template is seen by the whole company, a community one by everyone.

          Then agree what goes in: the whole project (`whole_project: true`), some
          workflows (`workflow_ids`, with `include_board` for every board and column),
          or single resources (`agent_ids`, `skill_ids`, `tool_ids`, `mcp_server_ids`,
          `asset_ids`, `config_item_ids`). Everything a chosen resource uses comes along;
          ids come from the list tools of this project. Agree on a name and a one-line
          summary.

          If the tool refuses, show the user each reason and fix it in the project first —
          typically a literal MCP header value that must become a config item
          (`config_item:NAME`), or a tool image that must be pinned by digest
          (`image@sha256:…`). Never edit the package to smuggle a literal secret back in.

          ## 2. A company or agency template

          1. Call with `target` (and `agency_id` for an agency), `name`, `summary` and the
             resources, without `confirm`. Nothing is published: you get a preview.
          2. Show the user the preview: who will see the template (`audience`), its
             contents — variables with their values, secrets by name, triggers (installed
             switched off), files with their sizes — and the `notes`.
          3. Only when the user agrees, call again with the same arguments and
             `confirm` set to the preview's `digest`. A package that changed since the
             preview is refused: preview again.

          A new version of a template: pass its identifier as `template` (from
          `search_template_catalog`, `source: company`). The resources default to the ones
          it was published from; preview and confirm as above.

          ## 3. A community template

          Every community template lives under a publisher **namespace**, and its catalog
          id is `namespace/slug`. Check `namespaces.yaml` in the repository: if the user
          already owns a namespace (their GitHub login is in its `owners`), use it.
          Otherwise add an entry for a new one in the same pull request —
          `name` (usually their GitHub login), `display_name`, `owners: [<login>]` —
          and leave `verified` out; only the maintainers set it. A pull request that
          changes a namespace its author does not own fails CI.

          Call `publish_template` with `target: community`, `namespace`, `slug`
          (lowercase words joined by dashes), `name` and the resources. Then make it
          portable — walk through this with the user:

          - Every exported `variables` entry carries its current value. For each one,
            ask whether it is specific to this project (an org slug, a channel, a
            branch). If so, add an `inputs` entry and replace the value with
            `{{inputs.<key>}}`. Inputs are only substituted in instructions, agent
            text, column purposes, workflow descriptions, custom MCP url/args/headers/env,
            trigger cron and title templates, and variable values.
          - Read every step's instructions and agent persona for names, URLs or ids
            that only make sense in this project; generalise them or turn them into inputs.
          - Show the user the result's `notes`: what stayed with the project (attached
            pages, runners, cloud roles, integrations, trackers, the team a trigger runs
            as) and how the installer gets it back.
          - Steps that publish pages list `page_create`, `request_review` or
            `page_chat_enable`; the install turns pages on in the project it creates, or
            adds a checklist item in an existing one. `page_publish` and `page_reply`
            are never listed: sessions get them on their own.
          - A step that routes a gate (`on_pass` / `on_fail` of `request_review` or
            `board_create_gate`) names columns in quotes. In a template with boards
            each must be one of its `columns` by its exact name, or the validator
            refuses the template. A workflow-only template routes to columns the
            installing project must have: say which in `SETUP.md`.
          - Write `README.md` (what it does, who it is for) and `SETUP.md` (what to do
            after installing: which integrations to connect, which secrets to add,
            which repository to attach). `SETUP.md` is required when `requires` is not empty.
          - Keep `version: 1` for a new template. Updating an existing template means
            increasing `version` by one.

          Then open the pull request:

          1. Fork #{Templates::RepositoryClient::REPOSITORY} (or branch, if the user has write access).
          2. Write `templates/<namespace>/<slug>/template.yaml` from `template_yaml`, and
             every entry of `files` next to it (`content` as text, `base64` decoded), byte
             for byte: add no trailing newline, or the skill snapshots fail their sha256.
          3. Run the repository's validator (`bin/validate`) and fix what it reports.
          4. Commit, push, and open the pull request against `#{Templates::RepositoryClient::BRANCH}`.
             In the description say what the template does, what it installs, and
             what it needs after install. Mention any third-party container images.
          5. Give the user the pull request URL.

          Aixle Builder has no access to the user's GitHub: in the Builder, stop at the
          package and tell the user to open the pull request from their own agent.
        GUIDE
      end

      def setup_project
        <<~GUIDE
          # Setting up an Aixle project from scratch

          Order matters: each stage needs ids or connections the earlier ones
          create. Carry the `project_id` from stage 1 into every later call.

          ## 1. Company, then project
          - `list_companies` — your active memberships and your role in each.
          - `create_project` — name + description; pass `company_id` when you
            belong to more than one company. Returns the `project_id`.
          - `update_project_settings` — name, description, artifacts language,
            state.
          - `list_project_members` — who can reach the project; their ids are
            what a board task's assignee takes.
          - `list_project_teams` / `create_project_team` — named groups of
            members a task can be assigned to (`assignee_team_id`) and a
            trigger can run as (`run_as_team_id`); each run goes to one member
            the team's strategy picks.

          ## 2. Integrations, before anything that depends on them
          - `list_integrations` — GitHub / GitLab / Bitbucket / Slack / Coder and whether
            each is connected.
          - Missing one? `get_integration_setup_url` returns the settings page;
            the user connects it in the browser. Credentials never come through
            MCP.
          - A git integration gates private repositories; Slack gates a Slack
            trigger. Connect them now rather than half-way through.

          ## 3. Repositories
          - `create_repository` — `full_name` + `integration_id` for a repo the
            app is installed on, or `public_url` for a public one (attached
            read-only and cloned without credentials, so no integration is
            needed). Requires company admin.
          - `list_repositories` / `update_repository` — branch, purpose,
            description.

          ## 4. Config items (the only place secrets live)
          - `create_config_item` — `secret` is stored encrypted, `variable` is
            plain text.
          - MCP server headers and env values reference a config item by key
            instead of carrying the secret. `list_config_items` masks values,
            and nothing ever reads one back.

          ## 5. Capabilities the steps will use
          - Tools: `list_project_tools` (attachable platform tools plus the
            project's own). `create_custom_tool` adds a docker-image tool, with
            its files (`create_tool_file_upload` for a binary) and the config
            items it needs; `get_custom_tool` reads one back in full.
          - MCP servers: `list_mcp_servers`. Add from the public catalog with
            `search_connector_catalog` -> `get_connector` -> `install_connector`,
            or register one by hand with `create_mcp_server`.
          - Skills: `list_skills`. Add from the registry with
            `search_skill_registry` -> `get_registry_skill` -> `install_skill`,
            or write your own with `create_skill` (SKILL.md content; the
            frontmatter needs a name and a description).
          - Files: `list_assets` shows what the project already has to work
            with.
          - Read the entry before installing anything: a connector's install
            target decides what actually runs, and a skill's SKILL.md is prompt
            text your agents will follow.

          ## 6. Agents
          - `list_agents` — the project's agents.
          - `create_agent` — the persona a step runs as. `get_agent` reads one
            in full before you reuse it.

          ## 7. Boards
          - A new project has NO board, and every other board tool fails until
            it exists. `setup_board` creates the first one, "Default" (key
            DEF), from a preset: `simple_kanban` (3 columns), `dev_team` (7),
            `full_sdlc` (19).
          - Columns and tasks belong to the project; a board is an ordered
            selection of its columns, and a column can sit on several boards.
            Column names are unique in the project. `list_boards` shows each
            board's key, version and columns; `create_board`, `update_board`
            (its `column_ids` replaces the board's columns: send the whole
            list, with the `version` you read) and `delete_board` (the
            grouping only: columns and tasks stay) shape them.
          - `list_board_columns`, `create_board_column`, `update_board_column`,
            `reorder_board_columns`, `delete_board_column` work on columns.
            Creating and reordering need `board` once the project has more
            than one. A column with tasks cannot be deleted.
          - `create_board_task` puts work on it; `move_board_task` between
            columns is what a column trigger reacts to.
          - Data a step reads or writes per card (a date, a number, a stage)
            goes in a task field, not in tags or the description:
            `create_board_field` defines it once per project, `create_board_task`
            and `update_board_task` set it under `fields` by its key, and
            `list_board_tasks` filters by it.
          - Files on a card: `create_task_asset_upload` returns an upload URL,
            the caller PUTs the bytes to it (`curl -T`), and
            `attach_task_asset` with the upload_id attaches them. Short text
            goes straight in `attach_task_asset`'s `content`. Never pass a
            binary file's bytes as an argument.
          - `archive_board_task` takes a card off the board reversibly (and
            puts it back with `archived: false`); `delete_board_task` destroys
            it with its comments, assets and gates. Archive unless the user
            asked to delete.

          ## 8. The workflow
          - Read `#{skill_uri('build-workflow')}` for the full sequence and
            `#{skill_uri('author-step')}` for writing one step. In short: `create_workflow` ->
            `create_workflow_step` per unit of work (agent + wiring in the same
            call) -> `create_sub_step` for checklists ->
            `reorder_workflow_steps`.

          ## 9. Automation
          - `create_workflow_trigger` with a `kind`: `column` (a card entering a
            board column — the column must already exist), `chat`, `schedule`
            (cron AND an explicit timezone, or Temporal schedules in UTC and
            drifts under daylight saving), `webhook` (returns the endpoint URL
            and a secret shown only in that response), `tracker`, `pull_request`
            (a review or comment on a pull request of a connected repository),
            or `event`.
          - The off-board kinds fire with nobody watching, so every step needs
            `allow_non_interactive` first — otherwise the trigger is rejected
            and the error names the steps.

          ## 10. Run it, then read the run
          - `trigger_workflow` starts one by hand. `list_workflow_runs` /
            `get_workflow_run` report state; `get_step_run` is what explains a
            failure (error category, retries, session diagnostics).
          - What the run produced: `get_workflow_run` lists the files its steps
            wrote to /workspace/outputs, `get_board_task` the files attached to
            a card; `read_asset` reads either. It returns text inline and a
            short-lived `download_url` for every file: download a binary one
            (a spreadsheet, a PDF) and open it locally.
          - `retry_step_run`, `skip_step_run` and `cancel_workflow_run` drive
            a run in flight. To finish an interactive step, `stop_session` its
            session (`get_step_run` names it): its outputs are collected and
            the step completes or fails on them.

          Shortcut: if a workflow elsewhere already does most of the job,
          `duplicate_workflow` copies it — steps, sub-steps and wiring — into
          this project. It returns a `needs_setup` list, because secrets,
          assets, repositories and integrations are never copied.
        GUIDE
      end

      def build_workflow
        <<~GUIDE
          # Building an Aixle workflow

          A workflow is an ordered set of steps. Each step runs an agent in a
          container with the tools, skills, MCP servers and files you give it.
          Steps can depend on other steps (a DAG), and each step can carry
          sub-steps — a checklist the agent ticks off as it works.

          Build top-down, and prefer inspecting before mutating:

          1. `list_projects` — pick the project; every workflow tool takes its `project_id`.
          2. `list_workflows` / `get_workflow` — see what already exists before adding.
             `get_workflow` also reports the workflow's base resources (tools, skills
             and MCP servers every step gets) — read them before wiring per-step ones.
          3. `create_workflow` — name + description. Returns the `workflow_id`.
             `update_workflow` renames it and sets the base resources.
             `duplicate_workflow` copies an existing one, into this project or another.
          4. Inspect what you can wire in: `list_project_tools`, `list_skills`,
             `list_mcp_servers`, `list_agents`. `get_agent`, `get_skill` and
             `get_mcp_server` return the full persona / skill content / server wiring
             when the list entry isn't enough to decide. Nothing suitable in the
             project yet? Add it from the public catalogs first:
             `search_connector_catalog` → `get_connector` → `install_connector` for
             MCP servers, `search_skill_registry` → `get_registry_skill` →
             `install_skill` for skills. Read the entry before installing — a
             connector's install target decides what runs, and a skill's SKILL.md is
             prompt text your agents will follow.
          5. For each step: `create_workflow_step` takes the wiring in one call —
             name, instructions, agent_id, position, plus `tool_ids`, `skill_ids`,
             `mcp_server_ids`, `depends_on_step_ids`, `bmad_enabled` and
             `allow_non_interactive`. Dependencies must already exist, so create
             the steps they point at first (or set them later with
             `update_workflow_step`).
          6. `create_sub_step` — break a step into a checklist when it has several
             distinct deliverables. `update_sub_step` / `delete_sub_step` /
             `reorder_sub_steps` edit, remove and reorder them; all take the
             `sub_step_id`s reported by `get_workflow_step`. See
             `#{skill_uri('author-step')}` for how to write a good step.
          7. `reorder_workflow_steps` — fix execution order by passing step ids.
          8. Connect a trigger, or the workflow only ever starts by hand:
             `create_workflow_trigger` with a `kind` —
             `column` (a card entering a board column), `chat` (a message to the bot),
             `schedule` (cron), `webhook` (an inbound HTTP call, which also returns the
             endpoint URL and secret), `tracker` (a task tracker event),
             `pull_request` (a review or comment on a pull request), or `event` (a
             custom platform event).
             `list_workflow_triggers` / `update_workflow_trigger` /
             `delete_workflow_trigger` manage them.
          9. `trigger_workflow` — start a run by hand. Leave `mode` out: each step then runs
             on its own or waits for a person, as its `allow_non_interactive` says.
             Track it with `list_workflow_runs` / `get_workflow_run`; read a single
             step run's error, retries and session diagnostics with `get_step_run`;
             read what it produced with `read_asset`; stop a run with `cancel_workflow_run`.
          10. Change a workflow that is already in use through a draft, so its triggers
             and board columns keep running the live version meanwhile:
             `create_workflow_draft` returns a `draft_workflow_id`. Edit the draft with
             the usual workflow, step and sub-step tools and test-run it with
             `trigger_workflow`, all by that id. `get_workflow_draft_diff` shows what
             applying it would change; `apply_workflow_draft` makes it live as one new
             version, and `discard_workflow_draft` drops it. A draft takes no triggers,
             and a card its test run moves does not start the column's workflow.

          Rules:
          - Ask the user before destructive actions (`delete_workflow`,
            `delete_workflow_step`, `delete_sub_step`, `delete_workflow_trigger`,
            `discard_workflow_draft`) and before `apply_workflow_draft`.
          - Read a step (`get_workflow`, or `get_workflow_step` for its full
            wiring) before editing it, or you will overwrite text you never saw.
            The same applies to every id list (`tool_ids`, `skill_ids`,
            `mcp_server_ids`, `depends_on_step_ids`, and the workflow's `base_*`
            lists): an update REPLACES the list, so read the current value first.
          - The off-board trigger kinds (chat, schedule, webhook, event, tracker,
            pull_request, email) fire with nobody watching, so every step must have
            `allow_non_interactive` set.
            A trigger whose workflow still has a human-gated step is rejected on
            save, and the error names the steps.
          - A `schedule` trigger needs a cron expression AND an explicit timezone —
            leave the timezone out and Temporal schedules in UTC, which drifts by an
            hour under daylight saving.
          - A chat trigger listens in exactly one channel: `chat_channel_id`, from
            `list_chat_channels`. A channel not listed is connected by a person in
            it: `create_chat_connect_code` (with the trigger's `trigger_id`) returns
            what they post there; create the trigger with `enabled: false` until
            `get_chat_connect_code` reports it redeemed.
          - Everything is scoped to what your account can access — a tool that
            returns "not allowed" means your role can't do that in this project.

          Starting from an empty project instead of an existing one?
          `#{skill_uri('setup-project')}` covers what has to exist first. The full domain
          model — entities, scoping, the container runtime a step executes in —
          is the `#{REFERENCE_URI}` resource.
        GUIDE
      end

      def author_step
        <<~GUIDE
          # Writing a good Aixle workflow step

          A step is one unit of agent work. Use `create_workflow_step` /
          `update_workflow_step`; break it into `create_sub_step` items when it has
          multiple deliverables.

          Instructions (the `instructions` field, markdown):
          - Say WHAT to do and WHAT to produce — the concrete deliverable and where
            it goes. Be specific about output files/paths.
          - Do NOT restate platform mechanics: session-completion rules, /workspace
            layout, or sub-step tracking. Session completion, sub-step tools and the
            file layout are automatic; every other tool must be attached, so do
            not list tools in the instructions but attach them to the step.
          - Keep it focused on this step alone; earlier steps' outputs are available
            to every later step that runs after them, directly or through others.
          - Instructions may hold references written by the builder's `@` picker:
            `{{asset:<id>}}`, `{{output:<step id>:<file>}}`, `{{step:<id>}}`,
            `{{mcp:<id>}}`, `{{tool:<id>}}`, `{{skill:<id>}}`, `{{config_item:<id>}}`.
            At run time each becomes the file's path or the name the agent sees. Keep every one you did not mean to remove when you rewrite
            instructions; `validate_workflow` reports any that no longer resolve.

          Wiring:
          - `agent_id` (from `list_agents`) picks who runs the step. `get_agent`
            returns that agent's full persona when the title isn't enough.
          - `required_agent_runtime` pins the step to one of
            #{Step::SUPPORTED_AGENT_RUNTIMES.map { |r| "`#{r}`" }.join(', ')}. Without it the
            step runs on the first runtime in the run owner's order (their Profile) that
            can start, and moves to the next one if it stops on quota or login; a
            pinned step never moves. Pass null in `update_workflow_step` to drop the pin; a step
            with a `reasoning_effort` refuses that, so pass `reasoning_effort: null` with it.
          - `tool_ids` / `skill_ids` / `mcp_server_ids` grant capabilities — attach
            only what the step needs (list them with list_project_tools / list_skills /
            list_mcp_servers, and read a skill's content with `get_skill` before
            deciding). Check the workflow's `base_*` lists in `get_workflow` first:
            those already apply to every step, so don't re-attach them here.
          - `mcp_tool_limits` holds a step to some tools of a remote MCP server:
            `{ "<server id>": ["search_crm_objects", "get_crm_object"] }`, with the
            names exactly as the server's own tools/list gives them. The agent sees
            only those tools, and a call to any other is refused. Ask the person which
            tools the step needs; when you have the server yourself, list its tools
            and propose the names. Say in the instructions what the agent does when
            a call is refused (for example, report it and stop).
          - `depends_on_step_ids` builds the DAG: a step runs after every step it
            depends on. A step can't be deleted while others depend on it.
          - `allow_non_interactive` lets the step run unattended. Every step needs it
            before a chat / schedule / webhook / tracker / pull_request / email trigger can be attached to
            the workflow.
          - Each of those id lists is REPLACED wholesale by an update — read the
            current value with `get_workflow_step` before changing one.

          Sub-steps:
          - One `create_sub_step` per distinct, checkable deliverable.
          - `required: false` for optional work.
          - The running agent marks them off, giving progress visibility.
          - `get_workflow_step` reports each sub-step's id; edit one with
            `update_sub_step` (name, instructions, position, required), drop one with
            `delete_sub_step`, and fix the order with `reorder_sub_steps` (which
            takes every sub-step id of the step).

          Prefer `get_workflow` to inspect the current shape and `get_workflow_step`
          to read a step in full before editing, and make one focused change per
          tool call.
        GUIDE
      end

      private

      def section(title, blurb, definitions)
        return nil if definitions.empty?

        lines = definitions.sort_by(&:name).map { |d| "- `#{d.name}` — #{summary(d.description)}" }
        [ "## #{title}", blurb, lines.join("\n") ].compact.join("\n") + "\n"
      end

      # First sentence only: this is a map, and the full text of every
      # description is already on the wire in `tools/list`.
      def summary(description)
        first = description.to_s.split(/(?<=[.!?])\s+/).first.to_s.strip
        return first if first.length <= 200

        "#{first[0, 200].sub(/\s+\S*\z/, '')}…"
      end
    end
  end
end

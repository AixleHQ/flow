# frozen_string_literal: true

module Tools
  # The personal MCP server's prompts: commands a person runs to start a task
  # (`/flow:debug_run 4821` in Claude Code). Each one reads the data the task
  # needs through the personal tools, as that person, before the model sees a
  # word, so it shows what the matching tool would show them and nothing more.
  # The guides the model reads are skills (PersonalMCPGuides), never prompts:
  # the model cannot run a prompt, and Codex never asks for them.
  class PersonalMCPPrompts
    # Claude Code splits a command's arguments on whitespace, so every argument
    # is one token.
    SPECS = [
      { name: "debug_run", title: "Find out why a run failed or stalled",
        description: "Use when a workflow run failed or seems stuck: loads the run, its steps and the " \
                     "log of the step in trouble, then asks for the cause and a fix.",
        arguments: [ { name: "run", required: true,
                       description: "Run id, from the run's page or the Runs list: 4821 or #4821." } ],
        tools: %w[get_workflow_run get_step_run get_session_log] },
      { name: "review_workflow", title: "Review a workflow before it runs",
        description: "Use before a workflow's first run, or after changing it: loads the workflow and its " \
                     "validation, then asks for a step-by-step review.",
        arguments: [ { name: "workflow", required: true,
                       description: "Workflow id, from the workflow's address in the builder: 312 or #312." } ],
        tools: %w[get_workflow validate_workflow] },
      { name: "my_tasks", title: "What's on my board",
        description: "Use to see what is assigned to you, directly or through a team, and what to pick up next.",
        arguments: [ { name: "project", required: false,
                       description: "Project id, from the project's address. Leave it out for every company " \
                                    "you belong to." } ],
        tools: %w[list_my_tasks] },
      { name: "tool_catalog", title: "Every tool on this server",
        description: "Use to see every tool this server serves you, grouped by area, one line each.",
        arguments: [], tools: [] }
    ].freeze

    MAX_CHARS = 20_000
    STEP_ERROR_CHARS = 600
    LOG_LINES = 200
    # ListMyTasks::MAX_LIMIT: one page per company is all a prompt shows.
    TASKS_PER_PAGE = 100
    COMPLETION_CANDIDATES = 100
    COMPLETION_VALUES = 20

    # A prompt is served only when every tool it reads through is in the
    # person's selection: switching off `get_session_log` hides `debug_run`.
    def self.available(definitions)
      served = definitions.map(&:name)
      SPECS.select { |spec| (spec[:tools] - served).empty? }
    end

    def initialize(user:, credential:, definitions:)
      @user = user
      @credential = credential
      @definitions = definitions
      @tools = definitions.index_by(&:name)
    end

    def render(name, args)
      args = (args || {}).to_h.symbolize_keys
      case name
      when "debug_run" then debug_run(args)
      when "review_workflow" then review_workflow(args)
      when "my_tasks" then my_tasks(args)
      when "tool_catalog" then result("Aixle tool catalog", PersonalMCPGuides.tool_catalog(@definitions))
      end
    rescue PersonalTools::Base::UnauthorizedError => e
      invalid!(e.message)
    end

    # Values are ids alone: a completion carries no label, and an id with its
    # name attached would be several arguments once the client splits it.
    # What was typed matches the start of an id or any part of a name.
    def complete(prompt, argument, value)
      needle = value.to_s.strip.delete_prefix("#").downcase
      completion_candidates(prompt, argument)
        .select { |id, name| needle.empty? || id.to_s.start_with?(needle) || name.to_s.downcase.include?(needle) }
        .first(COMPLETION_VALUES).map { |id, _| id.to_s }
    rescue PersonalTools::Base::UnauthorizedError
      []
    end

    private

    attr_reader :user, :credential

    def scope
      @scope ||= PersonalTools::PromptScope.new(user: user, credential: credential)
    end

    def completion_candidates(prompt, argument)
      case [ prompt, argument ]
      when %w[debug_run run] then scope.recent_runs(limit: COMPLETION_CANDIDATES)
      when %w[review_workflow workflow] then scope.workflows(limit: COMPLETION_CANDIDATES)
      when %w[my_tasks project] then scope.projects(limit: COMPLETION_CANDIDATES)
      else []
      end
    end

    # ── debug_run ──

    def debug_run(args)
      run_id = id_argument!(args, :run)
      missing = "Run #{run_id} not found"
      run = scope.run(run_id) || invalid!(missing)
      shown = read("get_workflow_run", project_id: run.project_id, run_id: run_id) || invalid!(missing)
      steps = shown["step_runs"].map do |row|
        read("get_step_run", project_id: run.project_id, step_run_id: row["id"]) || row
      end

      head = <<~TEXT
        Find out why this Aixle workflow run failed or stalled.

        ## Run #{run_id}
        - Workflow: #{run.workflow&.name} (id #{shown['workflow_id']}), project #{run.project.name} (id #{run.project_id})
        - State: #{shown['state']}, started #{shown['started_at'] || 'not yet'}, finished #{shown['completed_at'] || 'not yet'}
        #{"- Started for board task ##{shown['task_number']}: #{shown['task_title']}\n" if shown['task_number']}
        ## Step runs (get_step_run returns any of them in full)
        #{steps.each_with_index.map { |step, i| step_line(step, i) }.join("\n")}
      TEXT
      task = <<~TEXT
        ## Your task
        Find the cause, from what is above and from the tools (`get_step_run`, `get_session_log`,
        `get_workflow`), and propose a fix. Long silence is not proof of a hang: an agent thinking,
        or waiting on a slow tool, also looks silent, so weigh `idle_seconds` against what the log
        shows it doing. Ask the person before `retry_step_run`, `skip_step_run`,
        `cancel_workflow_run` or `stop_session`. The platform reference is linked below.
      TEXT
      log = log_section(steps, room: MAX_CHARS - head.length - task.length)

      result("Why run #{run_id} failed or stalled", [ head, log, task ].compact.join("\n"),
             link(PersonalMCPGuides::REFERENCE_URI, "aixle-system-reference"))
    end

    def step_line(step, index)
      timing = "started #{step['started_at'] || 'not yet'}, finished #{step['completed_at'] || 'not yet'}"
      line = "#{index + 1}. #{step['step']} (step run #{step['id']}): #{step['state']}, #{timing}"
      line += ", #{step['retry_count']} retries" if step["retry_count"].to_i.positive?
      return line if step["error_message"].blank? && step["error_category"].blank?

      line + "\n   Error#{" (#{step['error_category']})" if step['error_category']}: " \
             "#{cut(step['error_message'].to_s, STEP_ERROR_CHARS, 'get_step_run returns all of it')}"
    end

    # The step in trouble: the last one that failed, or else the first still
    # in flight. Only its session's log is read.
    def log_section(steps, room:)
      step = steps.reverse.find { |s| s["state"] == "failed" } ||
             steps.find { |s| StepRun::UNFINISHED_STATES.include?(s["state"]) && s["terminal_session"] }
      session_id = step&.dig("terminal_session", "id")
      return nil unless session_id

      log = read("get_session_log", session_id: session_id, lines: LOG_LINES)
      return "## Session log\nThe log of session #{session_id} could not be read.\n" unless log

      quota = log["quota_error"] ? "hit a provider quota (#{log['quota_error']['message']})" : "no provider quota error"
      silence = log["idle_seconds"] ? "silent for #{log['idle_seconds']} s" : "silence not measured (#{log['source']} log)"
      header = <<~TEXT
        ## Session log of "#{step['step']}" (session #{session_id}, last #{LOG_LINES} lines)
        #{log['state']}, #{silence}, #{quota}.#{" #{log['note']}" if log['note'].present?}
      TEXT
      tail = tail(log["log"].to_s.chomp, room - header.length - 300,
                  "get_session_log with session_id #{session_id} returns up to 2000 lines")
      "#{header}```\n#{tail}\n```\n"
    end

    # ── review_workflow ──

    def review_workflow(args)
      workflow_id = id_argument!(args, :workflow)
      missing = "Workflow #{workflow_id} not found"
      workflow = scope.workflow(workflow_id) || invalid!(missing)
      ids = { project_id: workflow.scope_id, workflow_id: workflow_id }
      definition = read("get_workflow", **ids) || invalid!(missing)
      validation = read("validate_workflow", **ids) || invalid!(missing)

      head = <<~TEXT
        Review this Aixle workflow before it runs.

        ## Validation (validate_workflow)
        #{findings('Errors (must fix)', validation['errors'])}
        #{findings('Warnings', validation['warnings'])}
      TEXT
      task = <<~TEXT
        ## Your task
        Read the step-authoring guide linked below, then review each step against it: its
        instructions, agent, wiring, dependencies and sub-steps. List concrete problems, step by
        step, with the change you would make. Propose the changes through a draft
        (`create_workflow_draft`, then edit the draft), and never apply one
        (`apply_workflow_draft`) without the person's go-ahead.
      TEXT
      json = JSON.pretty_generate(definition)
      body = "## Workflow (get_workflow)\n```json\n" \
             "#{cut(json, MAX_CHARS - head.length - task.length - 300, 'get_workflow returns it in full')}\n```\n"

      result("Review of workflow #{workflow_id}", [ head, body, task ].join("\n"),
             link(PersonalMCPGuides.skill_uri("author-step"), "author-step"))
    end

    def findings(title, items)
      return "#{title}: none." if items.blank?

      "#{title}:\n#{items.map { |item| "- #{item}" }.join("\n")}"
    end

    # ── my_tasks ──

    def my_tasks(args)
      pages = if args[:project].present?
        project_id = id_argument!(args, :project)
        missing = "Project #{project_id} not found"
        invalid!(missing) unless scope.project?(project_id)
        [ [ nil, read("list_my_tasks", project_id: project_id, limit: TASKS_PER_PAGE) || invalid!(missing) ] ]
      else
        scope.companies.map do |id, name|
          [ { id: id, name: name }, read("list_my_tasks", company_id: id, limit: TASKS_PER_PAGE) ]
        end
      end

      task = <<~TEXT
        ## Your task
        Summarize these tasks by project, most urgent first, and suggest what to pick up next and why.
        Change nothing: no moves, no comments, no edits.
      TEXT
      body = task_pages(pages, room: MAX_CHARS - task.length - 300)
      result("Board tasks assigned to me", "The board tasks assigned to me in Aixle, directly or through a team.\n\n" \
                                           "#{body}\n#{task}")
    end

    def task_pages(pages, room:)
      text = +""
      pages.each do |company, page|
        text << "## #{company[:name]} (company #{company[:id]})\n" if company
        text << tasks_text(company, page)
        next if text.length <= room

        return "#{text[0, room]}\n[Cut at #{MAX_CHARS} characters: list_my_tasks returns the rest.]\n"
      end
      text
    end

    def tasks_text(company, page)
      return "Its tasks could not be read.\n\n" unless page
      return "Nothing assigned.\n\n" if page["projects"].blank?

      lines = page["projects"].map do |project|
        rows = project["tasks"].map do |task|
          details = [ task["column"], task["priority"], (task["task_type"] unless task["task_type"] == "not_specified"),
                      task["team"] && "team #{task['team']}", task["tags"].presence&.join(", ") ].compact_blank
          "- ##{task['number']} #{task['title']} (#{details.join('; ')})"
        end
        "### #{project['project_name']} (project #{project['project_id']})\n#{rows.join("\n")}"
      end
      more = if page["has_more"]
        where = company ? "company_id #{company[:id]}" : "this project_id"
        "\n#{page['total'] - TASKS_PER_PAGE} more: list_my_tasks with #{where} and offset #{TASKS_PER_PAGE} returns them."
      end
      "#{lines.join("\n\n")}#{more}\n\n"
    end

    # ── shared ──

    # Through the tool the person would call themselves: its policy check, its
    # serializer, its masking. A refusal reads the same as an id that does not exist.
    def read(tool, **params)
      outcome = @tools.fetch(tool).handler_class.new(params: params, user: user, credential: credential).execute
      outcome[:exit_code].zero? ? JSON.parse(outcome[:stdout]) : nil
    rescue PersonalTools::Base::NotFoundError, PersonalTools::Base::UnauthorizedError
      nil
    end

    def id_argument!(args, name)
      value = args[name].to_s.strip
      match = value.match(/\A#?(\d+)\z/)
      invalid!("#{name} must be an id, such as 4821 or #4821 (got #{value.inspect})") unless match

      match[1].to_i
    end

    def invalid!(message)
      raise MCP::Server::RequestHandlerError.new(message, nil, error_type: :invalid_params,
                                                               error_code: JsonRpcHandler::ErrorCode::INVALID_PARAMS)
    end

    def cut(text, limit, rest)
      return text if text.length <= limit

      "#{text[0, [ limit, 0 ].max]}… [cut at #{limit} of #{text.length} characters: #{rest}]"
    end

    def tail(text, limit, rest)
      return text if text.length <= limit

      "[cut to the last #{limit} of #{text.length} characters: #{rest}]\n#{text[-[ limit, 0 ].max..]}"
    end

    def link(uri, name)
      { type: "resource_link", uri: uri, name: name, mimeType: "text/markdown" }
    end

    # One user message carries the data and the task; a resource link is a
    # content block of its own, so it follows as a second message.
    def result(description, text, resource_link = nil)
      messages = [ MCP::Prompt::Message.new(role: "user", content: { type: "text", text: text }) ]
      messages << MCP::Prompt::Message.new(role: "user", content: resource_link) if resource_link
      MCP::Prompt::Result.new(description: description, messages: messages)
    end
  end
end

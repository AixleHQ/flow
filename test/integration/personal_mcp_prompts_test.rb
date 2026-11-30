# frozen_string_literal: true

require "test_helper"

# The personal MCP server's prompts: commands a person runs, each rendering
# live data through the personal tools with that person's access.
class PersonalMCPPromptsTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user, name: "Reports")
    @token = @user.regenerate_mcp_token!

    @workflow = create(:workflow, scope: @project, name: "Nightly report")
    @fetch = create(:step, workflow: @workflow, name: "Fetch data", position: 1,
                           instructions: "Pull yesterday's orders into /workspace/outputs/orders.csv.")
    @write = create(:step, workflow: @workflow, name: "Write report", position: 2)
    @run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    create(:step_run, :completed, workflow_run: @run, step: @fetch)
    @failed = create(:step_run, :failed, workflow_run: @run, step: @write, retry_count: 2,
                                         error_category: "timeout", error_message: "Agent went quiet for 30 minutes")
  end

  def rpc(method, params = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def prompt(name, arguments = {})
    rpc("prompts/get", { name: name, arguments: arguments })
  end

  def prompt_text(name, arguments = {})
    body = prompt(name, arguments)
    assert_nil body["error"], body["error"].to_s
    body.dig("result", "messages").first.dig("content", "text")
  end

  def prompt_error(name, arguments = {})
    body = prompt(name, arguments)
    assert_equal(-32602, body.dig("error", "code"), body.to_s)
    body.dig("error", "message")
  end

  def failing_session_with_log(content)
    session = create(:terminal_session, :agent_session, :collected, user: @user, project: @project)
    create(:session_log, terminal_session: session, name: "terminal_output.log",
                         file: SessionLogUploader.upload(StringIO.new(content), :store),
                         file_size: content.bytesize, content_type: "text/plain")
    @failed.update!(terminal_session: session)
    session
  end

  def task_on(project, **attrs)
    board = Board.find_by(project: project) || create(:board, project: project)
    column = board.board_columns.first || create(:board_column, board: board, name: "In progress", position: 1)
    create(:board_task, board: board, board_column: column, **attrs)
  end

  test "prompts/list serves the commands with their titles and arguments" do
    prompts = rpc("prompts/list").dig("result", "prompts").index_by { |p| p["name"] }

    assert_equal %w[debug_run my_tasks review_workflow tool_catalog], prompts.keys.sort
    assert_equal "Find out why a run failed or stalled", prompts.dig("debug_run", "title")
    assert_equal "Review a workflow before it runs", prompts.dig("review_workflow", "title")
    assert_equal "What's on my board", prompts.dig("my_tasks", "title")
    assert_equal [ [ "run", true ] ], prompts.dig("debug_run", "arguments").map { |a| a.values_at("name", "required") }
    assert_equal [ [ "workflow", true ] ],
                 prompts.dig("review_workflow", "arguments").map { |a| a.values_at("name", "required") }
    assert_equal [ [ "project", false ] ], prompts.dig("my_tasks", "arguments").map { |a| [ a["name"], a["required"] || false ] }
    assert(prompts.values.all? { |p| p["description"].present? })
  end

  test "debug_run lays out the run, its steps and the failing step's log, then the task" do
    failing_session_with_log("fetching orders…\nERROR: upstream API returned 503\n")

    body = prompt("debug_run", { run: "##{@run.id}" })
    text = body.dig("result", "messages").first.dig("content", "text")

    assert_match(/Nightly report/, text)
    assert_match(/State: failed/, text)
    assert_match(/Fetch data .*: completed/, text)
    assert_match(/Write report .*: failed, .*2 retries/, text)
    assert_match(/Error \(timeout\): Agent went quiet for 30 minutes/, text)
    assert_match(/upstream API returned 503/, text)
    assert_match(/Long silence is not proof of a hang/, text)
    %w[retry_step_run skip_step_run cancel_workflow_run stop_session].each { |tool| assert_includes text, tool }
    assert_operator text.length, :<=, 20_000
    link = body.dig("result", "messages").last["content"]
    assert_equal({ "type" => "resource_link", "uri" => "aixle://reference/system" }, link.slice("type", "uri"))
  end

  test "debug_run cuts a long log to fit and says where the rest is" do
    failing_session_with_log(Array.new(200) { |i| "line #{i} #{'x' * 200}" }.join("\n"))

    text = prompt_text("debug_run", { run: @run.id.to_s })

    assert_operator text.length, :<=, 20_000
    assert_match(/cut to the last \d+ of \d+ characters: get_session_log/, text)
    assert_match(/line 199 /, text)
    assert_match(/Your task/, text)
  end

  test "an id the person cannot reach reads exactly like one that does not exist" do
    stranger = create(:user, :with_company)
    their_project = create(:project, company: stranger.companies.first, owner: stranger)
    their_workflow = create(:workflow, scope: their_project)
    their_run = create(:workflow_run, :failed, workflow: their_workflow, project: their_project, user: stranger)
    unknown = WorkflowRun.maximum(:id) + 1000

    assert_equal "Run #{their_run.id} not found", prompt_error("debug_run", { run: their_run.id.to_s })
    assert_equal "Run #{unknown} not found", prompt_error("debug_run", { run: unknown.to_s })
    assert_equal "Workflow #{their_workflow.id} not found",
                 prompt_error("review_workflow", { workflow: their_workflow.id.to_s })
    assert_equal "Workflow #{unknown} not found", prompt_error("review_workflow", { workflow: unknown.to_s })
    assert_equal "Project #{their_project.id} not found", prompt_error("my_tasks", { project: their_project.id.to_s })
  end

  test "a missing or malformed argument is refused with invalid params" do
    assert_match(/run/, prompt_error("debug_run"))
    assert_match(/must be an id/, prompt_error("debug_run", { run: "latest" }))
    assert_match(/workflow/, prompt_error("review_workflow"))
  end

  test "review_workflow embeds the workflow and its validation, and links the step guide" do
    body = prompt("review_workflow", { workflow: @workflow.id.to_s })
    text = body.dig("result", "messages").first.dig("content", "text")

    assert_match(/## Validation \(validate_workflow\)/, text)
    assert_match(/Pull yesterday's orders into/, text)
    assert_match(/"name": "Nightly report"/, text)
    assert_match(/create_workflow_draft/, text)
    assert_match(/never apply one/, text)
    assert_operator text.length, :<=, 20_000
    assert_equal "skill://author-step/SKILL.md", body.dig("result", "messages").last.dig("content", "uri")
  end

  test "my_tasks lists what is assigned to the person, for one project or every company" do
    task_on(@project, title: "Fix the CSV export", assignee: @user, priority: :high)
    colleague = create(:user, :employee, company: @company)
    @project.add_collaborator(colleague)
    task_on(@project, title: "Someone else's", assignee: colleague)

    everything = prompt_text("my_tasks")
    assert_match(/## #{@company.name} \(company #{@company.id}\)/, everything)
    assert_match(/Fix the CSV export/, everything)
    refute_match(/Someone else's/, everything)
    assert_match(/Change nothing/, everything)

    one = prompt_text("my_tasks", { project: "##{@project.id}" })
    assert_match(/### Reports \(project #{@project.id}\)/, one)
    assert_match(/Fix the CSV export/, one)
  end

  # A prompt is served only while its tools are, so a renamed tool would make
  # it vanish without a word.
  test "every tool a prompt reads through exists" do
    known = Tools::Registry.for_audience(:user).map(&:name)

    Tools::PersonalMCPPrompts::SPECS.each do |spec|
      assert_empty spec[:tools] - known, "#{spec[:name]} reads through a tool the registry does not serve"
    end
  end

  test "a prompt is hidden and refused once a tool it reads through is switched off" do
    @user.update!(mcp_enabled_tools: Tools::Registry.for_audience(:user).map(&:name) - %w[get_session_log])

    names = rpc("prompts/list").dig("result", "prompts").map { |p| p["name"] }
    refute_includes names, "debug_run"
    assert_includes names, "review_workflow"
    assert_equal(-32602, prompt("debug_run", { run: @run.id.to_s }).dig("error", "code"))
  end

  test "no prompt shows a config item's secret value" do
    secret = create(:config_item, :secret, scope: @project, name: "REPORT_API_KEY", value: "sk-live-do-not-leak-4242")
    @write.update!(config_item_ids: [ secret.id ])
    failing_session_with_log("starting\n")

    [ prompt_text("debug_run", { run: @run.id.to_s }),
      prompt_text("review_workflow", { workflow: @workflow.id.to_s }) ].each do |text|
      refute_includes text, "sk-live-do-not-leak-4242"
    end
  end

  test "arguments complete with the ids the person can reach, matched by id or name" do
    stranger = create(:user, :with_company)
    their_project = create(:project, company: stranger.companies.first, owner: stranger)
    their_run = create(:workflow_run, workflow: create(:workflow, scope: their_project), project: their_project,
                                      user: stranger)

    complete = lambda do |prompt, argument, value|
      rpc("completion/complete", { ref: { type: "ref/prompt", name: prompt },
                                   argument: { name: argument, value: value } }).dig("result", "completion", "values")
    end

    assert_equal [ @run.id.to_s ], complete.call("debug_run", "run", "")
    assert_equal [ @run.id.to_s ], complete.call("debug_run", "run", "nightly")
    refute_includes complete.call("debug_run", "run", their_run.id.to_s), their_run.id.to_s
    assert_equal [ @workflow.id.to_s ], complete.call("review_workflow", "workflow", "#")
    assert_equal [ @project.id.to_s ], complete.call("my_tasks", "project", "rep")
  end
end

# frozen_string_literal: true

require "test_helper"

class ContextBuilders::WorkflowContextTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project, name: "Product Planning", description: "End-to-end product planning workflow")

    @step1 = create(:step, workflow: @workflow, name: "Analyze", position: 1, instructions: "Run code analysis tools")
    @step2 = create(:step, workflow: @workflow, name: "Implement", position: 2, instructions: "Write the code",
      depends_on_step_ids: [ @step1.id ])
    @step3 = create(:step, workflow: @workflow, name: "Review", position: 3, instructions: "Check results")

    @workflow_run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user, mode: "non_interactive")
    @step_run = create(:step_run, :running, workflow_run: @workflow_run, step: @step2)
  end

  # -- AC #1: applicable? returns true for workflow step session --

  test "applicable? returns true when session has step_run" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    assert builder.applicable?
  end

  # -- AC #2: applicable? returns false for standalone session --

  test "applicable? returns false for standalone session" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    builder = ContextBuilders::WorkflowContext.new(session)
    assert_not builder.applicable?
  end

  test "the triggering message names its messenger and its sender" do
    @workflow_run.update!(shared_context: { "chat" => { "provider" => "slack", "actor" => { "id" => "U1" },
                                                        "text" => "deploy staging" } })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    section = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "trigger-message" }

    assert_includes section.content, "started by a Slack message from <@U1>"
    assert_includes section.content, "> deploy staging"
    assert_not_includes section.content, "Link to this message"
  end

  test "the triggering message links back to itself when its messenger gave a link" do
    url = "https://slack.com/archives/C1/p34?thread_ts=3.1&cid=C1"
    @workflow_run.update!(shared_context: { "chat" => { "provider" => "slack", "text" => "deploy staging", "url" => url } })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    section = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "trigger-message" }

    assert_includes section.content, "Link to this message: #{url}"
  end

  test "a step with the chat tools is told how to answer in the thread, notify the sender and read it" do
    @workflow_run.update!(shared_context: { "chat" => { "provider" => "teams", "text" => "deploy staging",
                                                        "actor" => { "id" => "b130c271-0000-4000-8000-000000000001", "name" => "Olo" } } })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    %w[chat_post_message chat_read_thread].each { |name| session.tools << Tool.shadow_for(Tools::Registry.fetch(name)) }

    section = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "trigger-message" }

    assert_includes section.content, "Answer in that thread with `chat_post_message` (Markdown `text`; `adaptive_card` for rich layout)."
    assert_includes section.content, 'To notify the person who sent it, add `mentions: ["b130c271-0000-4000-8000-000000000001"]`.'
    assert_includes section.content, "`chat_read_thread` reads the rest of the conversation."
  end

  test "a step without chat_post_message is told nothing it writes reaches the thread" do
    @workflow_run.update!(shared_context: { "chat" => { "provider" => "slack", "text" => "deploy staging" } })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    section = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "trigger-message" }

    assert_includes section.content, "This step has no `chat_post_message` tool: nothing it writes reaches the thread."
    assert_not_includes section.content, "Answer in that thread"
    assert_not_includes section.content, "chat_read_thread"
  end

  test "a button click tells the agent what was clicked, by whom, and which run posted the button" do
    @workflow_run.update!(shared_context: { "chat" => {
      "provider" => "slack", "actor" => { "id" => "U1" }, "aixle_user_id" => @user.id,
      "action" => { "id" => "review_approve", "label" => "Approve", "value" => "pr=42" },
      "origin" => { "workflow_run_id" => 7, "workflow" => "Review PR", "task_number" => 12 }
    } })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    sections = ContextBuilders::WorkflowContext.new(session).build
    click = sections.find { |s| s.tag == "trigger-click" }

    assert_nil(sections.find { |s| s.tag == "trigger-message" })
    assert_includes click.content, "started by a click on a Slack button from <@U1>"
    assert_includes click.content, "- action_id: `review_approve`"
    assert_includes click.content, "- value: `pr=42`"
    assert_includes click.content, "- clicked by Aixle user ##{@user.id}"
    assert_includes click.content, "- posted by run 7 of Review PR, about task #12"
  end

  # -- AC #3: workflow-context section --

  test "build produces workflow-context section with correct tag, priority, position" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    overview = sections.find { |s| s.tag == "workflow-context" }
    assert_not_nil overview
    assert_equal :important, overview.priority
    assert_equal :top, overview.position_hint
    assert_equal "workflow_context", overview.builder_name
  end

  test "workflow-context content includes workflow name, mode, and step position" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    content = sections.find { |s| s.tag == "workflow-context" }.content
    assert_includes content, "Product Planning"
    assert_includes content, "End-to-end product planning workflow"
    assert_includes content, "non_interactive"
    assert_includes content, @workflow_run.id.to_s
    assert_includes content, "Step 2 of 3"
  end

  # -- AC #4: current-step section --

  test "build produces current-step section with critical priority" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    step_section = sections.find { |s| s.tag == "current-step" }
    assert_not_nil step_section
    assert_equal :critical, step_section.priority
    assert_equal :middle, step_section.position_hint
  end

  test "current-step content includes step name and instructions" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    content = sections.find { |s| s.tag == "current-step" }.content
    assert_includes content, "Implement"
    assert_includes content, "Write the code"
  end

  test "a non-interactive step is launched with its instructions, so current-step does not repeat them" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run,
      mode: "non_interactive", initial_prompt: "Write the code")

    content = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "current-step" }.content
    assert_includes content, "## Step: Implement"
    assert_includes content, "the prompt this session started with"
    assert_not_includes content, "Write the code"
  end

  test "an interactive step gets no launch prompt, so current-step keeps its instructions" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run,
      mode: "interactive", initial_prompt: "Write the code")

    content = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "current-step" }.content
    assert_includes content, "Write the code"
    assert_not_includes content, "the prompt this session started with"
  end

  test "build returns exactly 2 sections for step without sub-steps" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build
    assert_equal 2, sections.length
    assert_equal %w[workflow-context current-step], sections.map(&:tag)
  end

  # -- Story 26.2: Sub-Steps Checklist --

  test "sub-steps section produced when step has sub-steps" do
    ss1 = create(:sub_step, step: @step2, name: "Analyze code", position: 1)
    ss2 = create(:sub_step, step: @step2, name: "Write tests", position: 2)
    ss3 = create(:sub_step, step: @step2, name: "Implement", position: 3)

    create(:sub_step_run, :completed, step_run: @step_run, sub_step: ss1)
    create(:sub_step_run, :in_progress, step_run: @step_run, sub_step: ss2)
    create(:sub_step_run, step_run: @step_run, sub_step: ss3)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    sub_section = sections.find { |s| s.tag == "sub-steps" }
    assert_not_nil sub_section
    assert_equal :important, sub_section.priority
    assert_equal :middle, sub_section.position_hint
  end

  test "sub-steps section includes status icons for all states" do
    ss1 = create(:sub_step, step: @step2, name: "Done step", position: 1)
    ss2 = create(:sub_step, step: @step2, name: "Active step", position: 2)
    ss3 = create(:sub_step, step: @step2, name: "Skipped step", position: 3)
    ss4 = create(:sub_step, step: @step2, name: "Pending step", position: 4)

    create(:sub_step_run, :completed, step_run: @step_run, sub_step: ss1)
    create(:sub_step_run, :in_progress, step_run: @step_run, sub_step: ss2)
    create(:sub_step_run, step_run: @step_run, sub_step: ss3, state: "skipped")
    create(:sub_step_run, step_run: @step_run, sub_step: ss4)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "sub-steps" }.content

    assert_includes content, "✅"
    assert_includes content, "🔄"
    assert_includes content, "⏭️"
    assert_includes content, "⬜"
  end

  test "sub-steps section includes note and data truncated" do
    ss1 = create(:sub_step, step: @step2, name: "Analysis", position: 1)
    create(:sub_step_run, :completed, step_run: @step_run, sub_step: ss1,
      note: "Analyzed codebase " + ("x" * 250),
      data: { "files" => 12, "issues" => 3 })

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "sub-steps" }.content

    assert_includes content, "→ Analyzed codebase"
    assert_includes content, "→ data:"
    assert_includes content, '"files"'
  end

  test "sub-steps section includes mark_sub_step instructions" do
    create(:sub_step, step: @step2, name: "Test step", position: 1)
    create(:sub_step_run, step_run: @step_run, sub_step: @step2.sub_steps.first)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "sub-steps" }.content

    assert_includes content, "mark_sub_step"
    assert_includes content, "in_progress"
    assert_includes content, "completed"
    assert_includes content, "Mark sub-steps yourself, never from a subagent"
  end

  test "no sub-steps section when step has no sub-steps" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    assert_nil sections.find { |s| s.tag == "sub-steps" }
  end

  # -- Story 26.3: Previous Steps Summary --

  test "history includes transitive dependencies but not completed independent branches" do
    @step3.update!(depends_on_step_ids: [ @step2.id ])
    create(:step_run, :completed, workflow_run: @workflow_run, step: @step1, step_note: "Canonical design")
    @step_run.update_columns(state: "completed", step_note: "Implementation evidence")
    independent = create(:step, workflow: @workflow, position: 4, name: "Independent audit")
    create(:step_run, :completed, workflow_run: @workflow_run, step: independent, step_note: "Unrelated result")
    review_run = create(:step_run, :running, workflow_run: @workflow_run, step: @step3)
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: review_run)

    content = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "previous-steps" }.content

    assert_includes content, "Canonical design"
    assert_includes content, "Implementation evidence"
    assert_not_includes content, "Independent audit"
    assert_not_includes content, "Unrelated result"
  end

  test "history is absent for a step with no dependencies even when another step has finished" do
    @step2.update!(depends_on_step_ids: [])
    create(:step_run, :completed, workflow_run: @workflow_run, step: @step1)
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    assert_nil ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "previous-steps" }
  end

  test "history uses the latest completed or skipped attempt of each dependency" do
    create(:step_run, :completed, workflow_run: @workflow_run, step: @step1, step_note: "Obsolete findings")
    create(:step_run, :skipped, workflow_run: @workflow_run, step: @step1, step_note: "Already covered by spec")
    create(:step_run, :failed, workflow_run: @workflow_run, step: @step1, step_note: "Unsuccessful attempt")
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    content = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "previous-steps" }.content

    assert_includes content, "Already covered by spec"
    assert_includes content, "⏭️"
    assert_not_includes content, "Obsolete findings"
    assert_not_includes content, "Unsuccessful attempt"
  end

  test "previous-steps section produced when earlier steps completed" do
    create(:step_run, :completed, workflow_run: @workflow_run, step: @step1, step_note: "Analyzed the code thoroughly")

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    prev_section = sections.find { |s| s.tag == "previous-steps" }
    assert_not_nil prev_section
    assert_equal :info, prev_section.priority
    assert_equal :middle, prev_section.position_hint
  end

  test "previous-steps content includes step name, icon, and note" do
    create(:step_run, :completed, workflow_run: @workflow_run, step: @step1, step_note: "Found 15 issues in codebase")

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "previous-steps" }.content

    assert_includes content, "Analyze"
    assert_includes content, "✅"
    assert_includes content, "Found 15 issues"
  end

  test "previous-steps shows skipped icon for skipped steps" do
    create(:step_run, :skipped, workflow_run: @workflow_run, step: @step1)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "previous-steps" }.content

    assert_includes content, "⏭️"
    assert_includes content, "skipped"
  end

  test "previous-steps truncates step note to 500 chars" do
    long_note = "A" * 600
    create(:step_run, :completed, workflow_run: @workflow_run, step: @step1, step_note: long_note)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "previous-steps" }.content

    assert_includes content, ("A" * 497) + "..."
    assert_not content.include?("A" * 600)
  end

  test "previous-steps includes completed sub-step names with notes" do
    ss = create(:sub_step, step: @step1, name: "Pre-analysis", position: 1)
    sr1 = create(:step_run, :completed, workflow_run: @workflow_run, step: @step1)
    create(:sub_step_run, :completed, step_run: sr1, sub_step: ss, note: "Sub-step done well")

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    content = builder.build.find { |s| s.tag == "previous-steps" }.content

    assert_includes content, "Pre-analysis"
    assert_includes content, "Sub-step done well"
  end

  test "no previous-steps section on first step" do
    first_step_run = create(:step_run, :running, workflow_run: @workflow_run, step: @step1)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: first_step_run)
    builder = ContextBuilders::WorkflowContext.new(session)
    sections = builder.build

    assert_nil sections.find { |s| s.tag == "previous-steps" }
  end

  test "no workflow-tools section: the sub-steps checklist already says how to mark them" do
    create(:sub_step, step: @step2, name: "Task A", position: 1)
    create(:sub_step_run, step_run: @step_run, sub_step: @step2.sub_steps.first)

    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)
    sections = ContextBuilders::WorkflowContext.new(session).build

    assert_nil sections.find { |s| s.tag == "workflow-tools" }
    assert_includes sections.find { |s| s.tag == "sub-steps" }.content, "mark_sub_step"
  end

  # -- AC #5: BUILDERS registration --

  test "current-step instructions carry rendered references, not tokens" do
    @step1.update!(output_asset_specs: [ { "name" => "findings.md" } ])
    @step2.update!(depends_on_step_ids: [ @step1.id ], instructions: "Fix what {{output:#{@step1.id}:findings.md}} lists.")
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    content = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "current-step" }.content

    assert_includes content, "Fix what `/workspace/assets/findings.md` lists."
  end

  test "earlier-files lists what earlier steps wrote, two links up included, by the nearest writer" do
    @step2.update!(depends_on_step_ids: [ @step1.id ])
    @step3.update!(depends_on_step_ids: [ @step2.id ])
    review_run = create(:step_run, :running, workflow_run: @workflow_run, step: @step3)
    analyze_run = create(:step_run, workflow_run: @workflow_run, step: @step1)
    create(:workflow_run_asset, workflow_run: @workflow_run, produced_by_step_run: analyze_run, name: "findings.md")
    create(:workflow_run_asset, workflow_run: @workflow_run, produced_by_step_run: analyze_run, name: "notes.md")
    create(:workflow_run_asset, workflow_run: @workflow_run, produced_by_step_run: @step_run, name: "notes.md")
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: review_run)

    section = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "earlier-files" }

    assert_equal :important, section.priority
    assert_includes section.content, "- `/workspace/assets/findings.md` — written by Analyze"
    assert_includes section.content, "- `/workspace/assets/notes.md` — written by Implement"
  end

  test "earlier-files counts files per top-level entry once there are too many to list" do
    @step2.update!(depends_on_step_ids: [ @step1.id ])
    review_run = create(:step_run, :running, workflow_run: @workflow_run, step: @step2)
    analyze_run = create(:step_run, workflow_run: @workflow_run, step: @step1)
    ContextBuilders::WorkflowContext::LISTED_FILES_LIMIT.times do |i|
      create(:workflow_run_asset, workflow_run: @workflow_run, produced_by_step_run: analyze_run, name: "screens/page-#{i}.png")
    end
    create(:workflow_run_asset, workflow_run: @workflow_run, produced_by_step_run: analyze_run, name: "summary.md")
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: review_run)

    content = ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "earlier-files" }.content

    assert_includes content, "51 files, too many to list one by one."
    assert_includes content, "- `/workspace/assets/screens/` — 50 files, written by Analyze"
    assert_includes content, "- `/workspace/assets/summary.md` — written by Analyze"
    assert_not_includes content, "page-0.png"
    assert_includes content, "`find /workspace/assets -type f` lists every file."
  end

  test "no earlier-files section when nothing upstream wrote a file" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, step_run: @step_run)

    assert_nil(ContextBuilders::WorkflowContext.new(session).build.find { |s| s.tag == "earlier-files" })
  end

  test "WorkflowContext is registered in BUILDERS after Workspace and before Tools" do
    builders = SessionContextConstructor::BUILDERS
    workspace_idx = builders.index(ContextBuilders::Workspace)
    wf_ctx_idx = builders.index(ContextBuilders::WorkflowContext)
    tools_idx = builders.index(ContextBuilders::Tools)

    assert_not_nil wf_ctx_idx, "WorkflowContext must be in BUILDERS"
    assert_operator wf_ctx_idx, :>, workspace_idx, "WorkflowContext must be after Workspace"
    assert_operator wf_ctx_idx, :<, tools_idx, "WorkflowContext must be before Tools"
  end
end

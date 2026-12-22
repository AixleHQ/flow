# frozen_string_literal: true

require "test_helper"

# Personal MCP workflow-trigger CRUD: the one surface over ColumnWorkflowBinding
# (kind=column) and TriggerBinding (slack / schedule / webhook / event).
class PersonalMCPTriggersTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    @workflow = create(:workflow, scope: @project)
    @token = @user.regenerate_mcp_token!
  end

  def call_tool(name, args = {}, token: @token)
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call",
                   params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def error?(body) = body.dig("result", "isError")
  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")

  def column_trigger!(mode: :auto, cooldown: 5)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: @workflow,
                                  trigger_mode: mode, cooldown_seconds: cooldown)
  end

  def event_trigger!(**attrs)
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                             event_type: "chat.message", **attrs)
  end

  test "create_workflow_trigger gives an email trigger its address and sender settings" do
    body = call_tool("create_workflow_trigger", { project_id: @project.id, workflow_id: @workflow.id, kind: "email",
                                                  name: "Intake", subject_column_id: @column.id,
                                                  email: { sender_policy: "members" } })

    assert_not error?(body), text(body)
    trigger = payload(body)
    assert_equal [ "email", "find_or_create_task" ], trigger.values_at("kind", "subject_policy")
    assert_match(/\A[a-z2-7]{16}@in\.flow\.test\z/, trigger.dig("email_inbox", "address"))

    updated = call_tool("update_workflow_trigger", { project_id: @project.id, workflow_id: @workflow.id, kind: "email",
                                                     trigger_id: trigger["id"], email: { sender_policy: "anyone", sender_name: "Desk" } })
    assert_not error?(updated), text(updated)
    assert_equal [ "anyone", "Desk" ], payload(updated)["email_inbox"].values_at("sender_policy", "sender_name")
  end

  test "create_workflow_trigger puts a given name at the start of an email trigger's address" do
    body = call_tool("create_workflow_trigger", { project_id: @project.id, workflow_id: @workflow.id, kind: "email",
                                                  email: { address_name: "deck-review" } })

    assert_not error?(body), text(body)
    assert_match(/\Adeck-review-[a-z2-7]{10}@in\.flow\.test\z/, payload(body).dig("email_inbox", "address"))
  end

  test "list_workflow_triggers reports column and event triggers together" do
    column_trigger!
    event_trigger!(name: "standup")

    triggers = payload(call_tool("list_workflow_triggers",
                                 { project_id: @project.id, workflow_id: @workflow.id }))["triggers"]

    assert_equal %w[chat column], triggers.map { |t| t["kind"] }.sort
    column = triggers.find { |t| t["kind"] == "column" }
    assert_equal @column.id, column["board_column_id"]
    assert_equal @column.name, column["column_name"]
    assert_equal "standup", triggers.find { |t| t["kind"] == "chat" }["name"]
  end

  test "create_workflow_trigger binds a board column" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "column",
                       board_column_id: @column.id, trigger_mode: "auto", cooldown_seconds: 7 })

    assert_not error?(body)
    trigger = payload(body)
    assert_equal "column", trigger["kind"]
    assert_equal 7, trigger["cooldown_seconds"]
    assert_equal @column.id, ColumnWorkflowBinding.find(trigger["id"]).board_column_id
  end

  test "a trigger created over the personal MCP is owned by the calling user" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "column",
                       board_column_id: @column.id })

    assert_not error?(body)
    trigger = payload(body)
    assert_equal({ "id" => @user.id, "name" => @user.name }, trigger["created_by"])
    assert_equal @user.id, ColumnWorkflowBinding.find(trigger["id"]).created_by_id
  end

  test "list_workflow_triggers names the creator, and reports none for a trigger without one" do
    column_trigger!
    event_trigger!(name: "standup")

    triggers = payload(call_tool("list_workflow_triggers",
                                 { project_id: @project.id, workflow_id: @workflow.id }))["triggers"]

    assert_nil triggers.find { |t| t["kind"] == "column" }["created_by"]
    assert_equal({ "id" => @user.id, "name" => @user.name },
                 triggers.find { |t| t["kind"] == "chat" }["created_by"])
  end

  test "create_workflow_trigger creates a slack trigger listening in a connected channel" do
    install = create(:integration, provider: :slack, status: :active, company: @company, project: nil)
    channel = connect_chat_channel(company: @company, integration: install, external_id: "C0DEPLOYS1", name: "deploys")
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "chat", chat_provider: "slack",
                       name: "on mention", chat_channel_id: channel.id, filter_predicate: { text: "ship" },
                       subject_policy: "create_task", subject_column_id: @column.id })

    assert_not error?(body), text(body)
    trigger = payload(body)
    assert_equal [ "chat", "slack" ], trigger.values_at("kind", "chat_provider")
    assert_equal "chat.message", trigger["event_type"]
    assert_equal [ channel.id, "#deploys" ], trigger["chat_channel"].values_at("id", "label")
    assert_equal({ "text" => "ship", "provider" => "slack" }, trigger["filter_predicate"])
    assert_equal "create_task", trigger["subject_policy"]
    assert_equal @user.id, TriggerBinding.find(trigger["id"]).created_by_id
  end

  test "create_workflow_trigger creates a cron schedule trigger" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "schedule",
                       name: "weekday standup",
                       schedule_config: { cron: "0 9 * * 1-5", timezone: "Europe/Berlin" } })

    assert_not error?(body)
    trigger = payload(body)
    assert_equal "schedule", trigger["kind"]
    assert_equal "schedule.fired", trigger["event_type"]
    assert_equal({ "cron" => "0 9 * * 1-5", "timezone" => "Europe/Berlin" }, trigger["schedule_config"])
  end

  test "create_workflow_trigger sets a schedule to skip while its last run is still going" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "schedule",
                       schedule_config: { cron: "*/10 * * * *", timezone: "UTC", skip_while_running: true } })

    assert_not error?(body)
    assert TriggerBinding.find(payload(body)["id"]).skip_while_running?
  end

  test "create_workflow_trigger provisions a webhook endpoint and returns its url and secret" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "webhook",
                       verification_strategy: "hmac_sha256", secret: "shh" })

    assert_not error?(body)
    trigger = payload(body)
    assert_match(/\Awebhook\./, trigger["event_type"])
    assert_match %r{/webhooks/in/wh-}, trigger["webhook_url"]
    assert_equal "shh", trigger["webhook_secret"]

    endpoint = WebhookEndpoint.find_by(slug: trigger["webhook_url"].split("/").last)
    assert_equal trigger["event_type"], endpoint.config["event_type"]
    assert_equal @project.id, endpoint.project_id
  end

  test "create_workflow_trigger's webhook demands a generated shared token by default" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "webhook" })

    assert_not error?(body)
    trigger = payload(body)
    endpoint = WebhookEndpoint.find_by!(slug: trigger["webhook_url"].split("/").last)
    assert_equal "shared_token", endpoint.verification_strategy
    assert_equal endpoint.secret, trigger["webhook_secret"]
    assert_operator trigger["webhook_secret"].length, :>=, 32
  end

  test "an off-board trigger is rejected while a step still waits on a human" do
    create(:step, workflow: @workflow, name: "Review copy", allow_non_interactive: false)

    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "chat", chat_provider: "slack" })

    assert error?(body)
    assert_match(/can't run unattended/i, text(body))
    assert_match(/Review copy/, text(body))
    assert_equal 0, @workflow.trigger_bindings.count
  end

  test "a schedule trigger without a cron expression is rejected" do
    body = call_tool("create_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "schedule",
                       schedule_config: { timezone: "UTC" } })

    assert error?(body)
    assert_match(/cron/i, text(body))
    assert_equal 0, @workflow.trigger_bindings.count
  end

  test "update_workflow_trigger edits each kind and leaves omitted fields alone" do
    column = column_trigger!
    event = event_trigger!(name: "standup", cooldown_seconds: 0)

    col_body = call_tool("update_workflow_trigger",
                         { project_id: @project.id, workflow_id: @workflow.id, kind: "column",
                           trigger_id: column.id, trigger_mode: "manual", cooldown_seconds: 30 })
    assert_not error?(col_body)
    assert_equal "manual", column.reload.trigger_mode
    assert_equal 30, column.cooldown_seconds

    other = connect_chat_channel(company: @company, external_id: "C0OTHER001")
    evt_body = call_tool("update_workflow_trigger",
                         { project_id: @project.id, workflow_id: @workflow.id, kind: "chat", chat_provider: "slack",
                           trigger_id: event.id, enabled: false, chat_channel_id: other.id, filter_predicate: { text: "go" } })
    assert_not error?(evt_body), text(evt_body)
    event.reload
    assert_not event.enabled
    assert_equal other, event.chat_conversation
    assert_equal({ "text" => "go", "provider" => "slack", "channel" => "C0OTHER001" }, event.filter_predicate)
    assert_equal "standup", event.name
  end

  test "update_workflow_trigger changes who an event trigger runs as, for the project owner only" do
    event = event_trigger!
    member = create(:user, company: @company)
    @project.add_collaborator(member)
    create(:agent_credential, user: member, company: @company)

    body = call_tool("update_workflow_trigger", { project_id: @project.id, workflow_id: @workflow.id, kind: "chat",
                                                  trigger_id: event.id, run_as_user_id: member.id })

    assert_not error?(body), text(body)
    assert_equal member, event.reload.created_by
    assert_equal 1, Audit.where(auditable: event, action: WorkflowTriggers::RunAs::AUDIT_ACTION).count

    denied = call_tool("update_workflow_trigger", { project_id: @project.id, workflow_id: @workflow.id, kind: "chat",
                                                    trigger_id: event.id, run_as_user_id: @user.id },
                       token: member.regenerate_mcp_token!)
    assert error?(denied)
    assert_match(/Not allowed to change_run_as/, text(denied))
    assert_equal member, event.reload.created_by
  end

  test "update_workflow_trigger will not switch a slack trigger on before Slack is connected" do
    event = event_trigger!(enabled: false)

    body = call_tool("update_workflow_trigger",
                     { project_id: @project.id, workflow_id: @workflow.id, kind: "chat", chat_provider: "slack",
                       trigger_id: event.id, enabled: true })

    assert error?(body)
    assert_includes text(body), TriggerBinding.chat_not_connected("Slack")
    assert_not event.reload.enabled
  end

  test "delete_workflow_trigger removes each kind" do
    column = column_trigger!
    event = event_trigger!

    assert_difference -> { ColumnWorkflowBinding.count }, -1 do
      body = call_tool("delete_workflow_trigger",
                       { project_id: @project.id, workflow_id: @workflow.id, kind: "column", trigger_id: column.id })
      assert_not error?(body)
    end

    assert_difference -> { TriggerBinding.count }, -1 do
      body = call_tool("delete_workflow_trigger",
                       { project_id: @project.id, workflow_id: @workflow.id, kind: "chat", trigger_id: event.id })
      assert_not error?(body)
    end
  end

  test "another company's workflow and triggers are unreachable" do
    outsider = create(:user, :with_company)
    other_project = create(:project, company: outsider.companies.first, owner: outsider)
    other_workflow = create(:workflow, scope: other_project)
    other_trigger = create(:trigger_binding, project: other_project, workflow: other_workflow,
                                             created_by: outsider, event_type: "chat.message")

    listed = call_tool("list_workflow_triggers", { project_id: @project.id, workflow_id: other_workflow.id })
    assert error?(listed)
    assert_match(/not found/i, text(listed))

    deleted = call_tool("delete_workflow_trigger",
                        { project_id: @project.id, workflow_id: @workflow.id,
                          kind: "chat", trigger_id: other_trigger.id })
    assert error?(deleted)
    assert TriggerBinding.exists?(other_trigger.id)
  end

  test "a read-only viewer can list triggers but not create them" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    vtoken = viewer.regenerate_mcp_token!

    assert_not error?(call_tool("list_workflow_triggers",
                                { project_id: @project.id, workflow_id: @workflow.id }, token: vtoken))

    write = call_tool("create_workflow_trigger",
                      { project_id: @project.id, workflow_id: @workflow.id, kind: "column",
                        board_column_id: @column.id }, token: vtoken)
    assert error?(write)
    assert_match(/not allowed/i, text(write))
  end
end

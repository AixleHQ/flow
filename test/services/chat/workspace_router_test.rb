# frozen_string_literal: true

require "test_helper"

# One Slack workspace connected by two companies as peers
# (docs/design/shared-chat-workspaces.md §10): a message reaches only the
# companies that connected its channel, each through an event of its own.
class Chat::WorkspaceRouterTest < ActiveJob::TestCase
  setup do
    stub_slack_client!.channel_names = { "C0NEWCHAN1" => "newchan" }
    @acme = company_with_slack("Acme")
    @globex = company_with_slack("Globex")
    @endpoint = WebhookEndpoint.find_by!(slug: "slack-team-T1")
  end

  # A company, an owner, a project with an unattended workflow, and its own
  # install of the shared workspace T1.
  def company_with_slack(name)
    owner = create(:user, :with_company)
    company = owner.companies.first
    company.update!(name: name)
    project = create(:project, owner: owner, company: company, name: "#{name} ops")
    workflow = create(:workflow, scope: project, name: "#{name} deploy")
    create(:step, workflow: workflow, allow_non_interactive: true)
    fake_slack.team_id = "T1"
    install = Slack::IntegrationService.new(company: company, connected_by: owner).create_from_oauth(code: SecureRandom.hex)
    { company: company, owner: owner, project: project, workflow: workflow, install: install }
  end

  def trigger_for(tenant, channel, **attrs)
    create(:trigger_binding, project: tenant[:project], workflow: tenant[:workflow], created_by: tenant[:owner],
                             chat_channel: nil, enabled: false, **attrs).tap do |binding|
      binding.update!(enabled: true, chat_conversation: connect_chat_channel(company: tenant[:company], integration: tenant[:install],
                                                                             external_id: channel, name: channel.downcase))
    end
  end

  def mention(text, channel:, key: SecureRandom.hex)
    received = ReceivedWebhook.create!(webhook_endpoint: @endpoint, idempotency_key: key, event_type: "slack", raw_payload: {
      "type" => "event_callback", "event_id" => key, "team_id" => "T1",
      "event" => { "type" => "app_mention", "channel" => channel, "user" => "U0PERSON1", "text" => "<@U0BOTFAKE0> #{text}",
                   "ts" => "5.5" }
    })
    Webhooks::ProcessEventJob.perform_now(received.id)
  end

  def create_outsider_in(tenant)
    user = create(:user, :employee, company: tenant[:company])
    tenant[:project].add_collaborator(user)
    user
  end

  test "the companies share one workspace, and its endpoint hears through the first install" do
    assert_equal @acme[:install].chat_workspace, @globex[:install].chat_workspace
    assert_equal @acme[:install].id, @endpoint.config["integration_id"]
  end

  test "a message reaches each company that connected its channel, as an event of its own, and no other" do
    acme = trigger_for(@acme, "C0SHARED01")
    globex = trigger_for(@globex, "C0SHARED01")
    trigger_for(@globex, "C0GLOBEX01")
    fired = []
    WorkflowService.stubs(:enqueue).with { |**args| fired << args[:project] }.returns(build(:workflow_run))

    mention("deploy", channel: "C0SHARED01", key: "Ev1")

    assert_equal [ @acme[:project], @globex[:project] ].sort_by(&:id), fired.sort_by(&:id)
    events = TriggerEvent.where(event_type: Chat::EVENT_TYPE).order(:company_id)
    assert_equal [ @acme[:company].id, @globex[:company].id ].sort, events.map(&:company_id)
    assert_equal [ "slack:Ev1:c#{@acme[:company].id}", "slack:Ev1:c#{@globex[:company].id}" ].sort, events.map(&:dedup_key).sort
    assert_equal({ @acme[:company].id => @acme[:install].id, @globex[:company].id => @globex[:install].id },
                 events.to_h { |e| [ e.company_id, e.data["integration_id"] ] })
    assert_equal [ acme.id, globex.id ].sort, TriggerDispatch.pluck(:trigger_binding_id).sort
  end

  test "a channel only one company connected is that company's alone" do
    trigger_for(@globex, "C0GLOBEX01")
    WorkflowService.expects(:enqueue).once.with(has_entries(project: @globex[:project])).returns(build(:workflow_run))

    mention("deploy", channel: "C0GLOBEX01")

    assert_equal [ @globex[:company].id ], TriggerEvent.pluck(:company_id)
  end

  test "help is answered once, naming each company, and lists only what listens in that channel" do
    trigger_for(@acme, "C0SHARED01", filter_predicate: { "text" => "ship" })
    trigger_for(@globex, "C0SHARED01", filter_predicate: { "text" => "release" })
    trigger_for(@globex, "C0GLOBEX01", filter_predicate: { "text" => "secret" })

    mention("/help", channel: "C0SHARED01")

    replies = fake_slack.posted_messages.select { |m| m[:channel] == "C0SHARED01" }
    assert_equal 1, replies.size
    text = replies.sole[:text]
    assert_includes text, "_[Acme]_"
    assert_includes text, "_[Globex]_"
    assert_not_includes text, "ops", "projects are not named where guests may read"
    assert_not_includes text, "secret"
    assert_equal 0, TriggerEvent.count
  end

  test "a code either company asked for connects the channel to that company only" do
    _record, code = ChatConnectCode.issue!(project: @globex[:project], provider: "slack", user: @globex[:owner], channel: "newchan")

    mention("connect #{code}", channel: "C0NEWCHAN1")

    connection = ChatChannelConnection.sole
    assert_equal [ @globex[:company], @globex[:install].chat_workspace ],
                 [ connection.company, connection.chat_conversation.chat_workspace ]
    assert_match(%r{\Ahttps://fake-workspace\.slack\.com/archives/C0NEWCHAN1/p}, connection.confirmation_url)
  end

  test "one company's agent leaves another's bot messages alone in a channel they share" do
    acme_trigger = trigger_for(@acme, "C0SHARED01")
    trigger_for(@globex, "C0SHARED01")
    run = create(:workflow_run, workflow: @acme[:workflow], project: @acme[:project], user: @acme[:owner])
    session = create(:terminal_session, :running, :agent_session, user: @acme[:owner], project: @acme[:project],
                                                                  mode: "non_interactive", initial_prompt: "x")
    create(:step_run, workflow_run: run, step: @acme[:workflow].steps.first, terminal_session: session)
    session.integrations << @acme[:install]
    globex_message = "1700000000.000900"
    ChatMessage.record!(conversation: acme_trigger.chat_conversation, message_id: globex_message,
                        company_id: @globex[:company].id)

    posted = InternalTools::ChatPostMessage.new(params: { provider: "slack", conversation: "C0SHARED01", text: "ours" },
                                                session: session.reload).execute
    own = JSON.parse(posted[:stdout])["message_id"]
    edit = ->(id) { InternalTools::ChatUpdateMessage.new(params: { provider: "slack", conversation: "C0SHARED01", message_id: id, text: "x" }, session: session).execute }

    assert_equal 0, edit.call(own)[:exit_code]
    refused = edit.call(globex_message)
    assert_equal 1, refused[:exit_code]
    assert_match(/was not posted for Acme/, refused[:stderr])
    assert_equal [ own ], fake_slack.updated_messages.pluck(:ts)
  end

  # A third company on the workspace, which connected it for its alpha project only.
  def tenant_with_project_slack(name)
    owner = create(:user, :with_company)
    company = owner.companies.first
    company.update!(name: name)
    alpha, beta = %w[alpha beta].map { |suffix| create(:project, owner: owner, company: company, name: "#{name} #{suffix}") }
    workflows = [ alpha, beta ].map do |project|
      create(:workflow, scope: project, name: "#{project.name} deploy").tap do |workflow|
        create(:step, workflow: workflow, allow_non_interactive: true)
      end
    end
    fake_slack.team_id = "T1"
    install = Slack::IntegrationService.new(company: company, connected_by: owner, project: alpha, company_wide: false)
                                       .create_from_oauth(code: SecureRandom.hex)
    { company: company, owner: owner, project: alpha, workflow: workflows.first, other: beta,
      other_workflow: workflows.last, install: install }
  end

  test "a workspace connected for one project reaches that project's triggers and no other project's" do
    initech = tenant_with_project_slack("Initech")
    trigger_for(initech, "C0INITECH1")
    beta = build(:trigger_binding, project: initech[:other], workflow: initech[:other_workflow], created_by: initech[:owner],
                                   chat_channel: nil, enabled: false)
    beta.chat_conversation = ChatConversation.find_by!(external_id: "C0INITECH1")
    assert_not beta.valid?
    assert_includes beta.errors[:chat_channel], "is in a workspace connected for another project"
    WorkflowService.expects(:enqueue).once.with(has_entries(project: initech[:project])).returns(build(:workflow_run))

    mention("deploy", channel: "C0INITECH1")

    assert_equal [ [ initech[:company].id, initech[:project].id ] ], TriggerEvent.pluck(:company_id, :project_id)
  end

  test "a code asked for in another project connects nothing in a workspace connected for one project" do
    initech = tenant_with_project_slack("Initech")
    record, code = ChatConnectCode.issue!(project: initech[:other], provider: "slack", user: initech[:owner], channel: "newchan")

    mention("connect #{code}", channel: "C0NEWCHAN1")

    assert_not ChatChannelConnection.exists?
    assert_equal "Posted in a workspace connected for another project", record.reload.failure_reason
  end

  # A company that connected the shared workspace T1 for two of its projects.
  def tenant_with_two_projects(name)
    owner = create(:user, :with_company)
    company = owner.companies.first
    company.update!(name: name)
    alpha, beta = %w[alpha beta].map { |suffix| create(:project, owner: owner, company: company, name: "#{name} #{suffix}") }
    workflows = [ alpha, beta ].to_h do |project|
      workflow = create(:workflow, scope: project, name: "#{project.name} deploy")
      create(:step, workflow: workflow, allow_non_interactive: true)
      [ project, workflow ]
    end
    fake_slack.team_id = "T1"
    installs = [ alpha, beta ].to_h do |project|
      [ project, Slack::IntegrationService.new(company: company, connected_by: owner, project: project, company_wide: false)
                                          .create_from_oauth(code: SecureRandom.hex) ]
    end
    { company: company, owner: owner, alpha: alpha, beta: beta, workflows: workflows, installs: installs }
  end

  test "a company's two project installs of one workspace fire only the channel's project, once" do
    umbrella = tenant_with_two_projects("Umbrella")
    alpha_conv = connect_chat_channel(company: umbrella[:company], integration: umbrella[:installs][umbrella[:alpha]],
                                      external_id: "C0ALPHA001", name: "alpha-deploys", project: umbrella[:alpha])
    alpha_trigger = create(:trigger_binding, project: umbrella[:alpha], workflow: umbrella[:workflows][umbrella[:alpha]],
                                             created_by: umbrella[:owner], chat_channel: nil, enabled: false)
    alpha_trigger.update!(enabled: true, chat_conversation: alpha_conv)

    # Beta cannot even bind a trigger to Alpha's channel.
    beta_bound = build(:trigger_binding, project: umbrella[:beta], workflow: umbrella[:workflows][umbrella[:beta]],
                                         created_by: umbrella[:owner], chat_channel: nil, enabled: false)
    beta_bound.chat_conversation = alpha_conv
    assert_not beta_bound.valid?
    assert_includes beta_bound.errors[:chat_channel], "is not connected to this project"

    fired = []
    WorkflowService.stubs(:enqueue).with { |**args| fired << args[:project]; true }.returns(build(:workflow_run))

    mention("deploy", channel: "C0ALPHA001", key: "EvA")

    assert_equal [ umbrella[:alpha] ], fired
    assert_equal [ [ umbrella[:company].id, umbrella[:alpha].id ] ], TriggerEvent.pluck(:company_id, :project_id)
    assert_equal [ "slack:EvA:c#{umbrella[:company].id}:p#{umbrella[:alpha].id}" ], TriggerEvent.pluck(:dedup_key)
    assert_equal [ alpha_trigger.id ], TriggerDispatch.pluck(:trigger_binding_id)
  end

  # A company that connected the shared workspace T1 both company-wide and for
  # its alpha project.
  def tenant_company_wide_and_project(name)
    owner = create(:user, :with_company)
    company = owner.companies.first
    company.update!(name: name)
    alpha, beta = %w[alpha beta].map { |suffix| create(:project, owner: owner, company: company, name: "#{name} #{suffix}") }
    workflows = [ alpha, beta ].to_h do |project|
      workflow = create(:workflow, scope: project, name: "#{project.name} deploy")
      create(:step, workflow: workflow, allow_non_interactive: true)
      [ project, workflow ]
    end
    fake_slack.team_id = "T1"
    company_wide = Slack::IntegrationService.new(company: company, connected_by: owner).create_from_oauth(code: SecureRandom.hex)
    alpha_install = Slack::IntegrationService.new(company: company, connected_by: owner, project: alpha, company_wide: false)
                                             .create_from_oauth(code: SecureRandom.hex)
    { company: company, owner: owner, alpha: alpha, beta: beta, workflows: workflows,
      company_wide: company_wide, alpha_install: alpha_install }
  end

  test "a company-wide install beside a project install never double-fires a trigger" do
    org = tenant_company_wide_and_project("Hooli")
    channel = connect_chat_channel(company: org[:company], integration: org[:company_wide], external_id: "C0SHARED01", name: "shared")
    triggers = [ org[:alpha], org[:beta] ].to_h do |project|
      binding = create(:trigger_binding, project: project, workflow: org[:workflows][project],
                                         created_by: org[:owner], chat_channel: nil, enabled: false)
      binding.update!(enabled: true, chat_conversation: channel)
      [ project, binding ]
    end
    fired = []
    WorkflowService.stubs(:enqueue).with { |**args| fired << args[:project]; true }.returns(build(:workflow_run))

    mention("deploy", channel: "C0SHARED01", key: "EvX")

    # Alpha fires through its own install, beta through the company-wide one — each once.
    assert_equal [ org[:alpha], org[:beta] ].sort_by(&:id), fired.sort_by(&:id)
    assert_equal 2, TriggerDispatch.count, "each binding fires exactly once"
    assert_equal [ triggers[org[:alpha]].id, triggers[org[:beta]].id ].sort, TriggerDispatch.pluck(:trigger_binding_id).sort
    assert_equal [ "slack:EvX:c#{org[:company].id}", "slack:EvX:c#{org[:company].id}:p#{org[:alpha].id}" ].sort,
                 TriggerEvent.pluck(:dedup_key).sort
  end

  test "two company-wide installs of one workspace collapse to a single fire" do
    org = tenant_company_wide_and_project("Hooli")
    org[:alpha_install].update!(project: nil)
    channel = connect_chat_channel(company: org[:company], integration: org[:company_wide], external_id: "C0SHARED01", name: "shared")
    beta_trigger = create(:trigger_binding, project: org[:beta], workflow: org[:workflows][org[:beta]],
                                            created_by: org[:owner], chat_channel: nil, enabled: false)
    beta_trigger.update!(enabled: true, chat_conversation: channel)
    WorkflowService.expects(:enqueue).once.with(has_entries(project: org[:beta])).returns(build(:workflow_run))

    mention("deploy", channel: "C0SHARED01", key: "EvY")

    assert_equal [ "slack:EvY:c#{org[:company].id}" ], TriggerEvent.pluck(:dedup_key)
    assert_equal [ beta_trigger.id ], TriggerDispatch.pluck(:trigger_binding_id)
  end

  test "a code from a project install binds the channel to that project" do
    umbrella = tenant_with_two_projects("Umbrella")
    stub_slack_client!.channel_names = { "C0NEWCHAN1" => "newchan" }
    _record, code = ChatConnectCode.issue!(project: umbrella[:beta], provider: "slack", user: umbrella[:owner],
                                           channel: "newchan", integration: umbrella[:installs][umbrella[:beta]])

    mention("connect #{code}", channel: "C0NEWCHAN1")

    connection = ChatChannelConnection.sole
    assert_equal [ umbrella[:company].id, umbrella[:beta].id ], [ connection.company_id, connection.project_id ]
  end

  test "a workspace connected for one project offers only that project's workflows" do
    initech = tenant_with_project_slack("Initech")

    titles = Chat::RunCatalog.entries(initech[:owner], initech[:install]).map(&:title)

    assert_equal [ "Initech alpha deploy — Initech alpha" ], titles
  end

  test "a person in both companies picks among both companies' workflows from Slack" do
    person = @acme[:owner]
    person.company_memberships.create!(company: @globex[:company], role: "employee", state: "active", accepted_at: Time.current)
    @globex[:project].add_collaborator(person)

    titles = Chat::RunCatalog.entries(person, @acme[:install]).map(&:title)

    assert_includes titles, "Acme deploy — Acme ops (Acme)"
    assert_includes titles, "Globex deploy — Globex ops (Globex)"
    assert_equal [ "Acme deploy — Acme ops" ], Chat::RunCatalog.entries(create_outsider_in(@acme), @acme[:install]).map(&:title)
  end
end

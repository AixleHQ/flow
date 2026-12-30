# frozen_string_literal: true

require "test_helper"

# The chat_* tools against both messengers: Slack through its fake client, Teams
# through WebMock at the Connector and Graph.
class InternalTools::ChatToolsTest < ActiveSupport::TestCase
  GRAPH = "https://graph.microsoft.com/v1.0"
  OLO = "b130c271-0000-4000-8000-000000000001"
  ANA = "a7e1c0de-0000-4000-8000-000000000002"

  setup do
    with_teams_enabled
    stub_teams_token!
    stub_teams_token!(tenant: TEAMS_CUSTOMER_TENANT, token: "graph-token")
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @teams = Integration.create!(provider: :teams, company: @company, connected_by: @user, name: "Contoso",
                                 status: :active, settings: { "tenant_id" => TEAMS_CUSTOMER_TENANT })
    @channel = ChatConversation.record_teams!(integration: @teams, activity: teams_activity)
    @channel.update!(team_aad_group_id: "1b22f251-0000-4000-8000-000000000001")
    @thread = "#{TEAMS_SERVICE_URL}v3/conversations/19%3Aabc%40thread.tacv2%3Bmessageid%3D1700000000001/activities"
    @origin = Chat::TeamsProvider.run_context(TriggerEvent.new(data: {
      "provider" => "teams", "integration_id" => @teams.id, "conversation" => { "id" => "19:abc@thread.tacv2", "type" => "channel" },
      "thread_id" => "1700000000001", "message_id" => "1700000000002", "raw_text" => "deploy"
    }))
    @session = session_for(@origin)
  end

  # The session's integration set is what the chat tools reach (design §5.3): the install the run
  # came from, and the ones attached.
  def session_for(shared_context, attached: [ @teams ])
    workflow = create(:workflow, scope: @project)
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user, shared_context: shared_context)
    step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: workflow))
    session = create(:terminal_session, :running, :agent_session, user: @user, project: @project,
                                                                  mode: "non_interactive", initial_prompt: "x")
    step_run.update!(terminal_session: session)
    session.integrations << attached
    session.reload
  end

  def run_tool(klass, params = {}, session: @session, **more)
    klass.new(params: params.merge(more), session: session).execute
  end

  test "posting from a Teams-started run answers in its thread as Markdown" do
    posted = stub_request(:post, @thread)
             .with(body: hash_including("textFormat" => "markdown", "text" => "**Done**"))
             .to_return(status: 201, body: { id: "1700000000777" }.to_json)

    result = run_tool(InternalTools::ChatPostMessage, text: "**Done**")

    assert_equal 0, result[:exit_code], result[:stderr]
    assert_requested posted
    assert_equal({ "provider" => "teams", "conversation" => "19:abc@thread.tacv2", "thread" => "1700000000001",
                   "message_id" => "1700000000777" }, JSON.parse(result[:stdout]))
  end

  test "a new thread in a channel connected to the company, named by team and channel" do
    ChatChannelConnection.create!(chat_conversation: @channel, company: @company)
    started = stub_request(:post, "#{TEAMS_SERVICE_URL}v3/conversations")
              .with(body: hash_including("channelData" => { "channel" => { "id" => "19:abc@thread.tacv2" },
                                                            "tenant" => { "id" => TEAMS_CUSTOMER_TENANT } }))
              .to_return(status: 201, body: { id: "19:abc@thread.tacv2;messageid=1700000000900", activityId: "1700000000900" }.to_json)

    result = run_tool(InternalTools::ChatPostMessage, text: "Weekly report", conversation: "Sales/Onboarding", new_thread: true)

    assert_requested started
    assert_equal [ "1700000000900", "1700000000900" ], JSON.parse(result[:stdout]).values_at("thread", "message_id")
  end

  test "a conversation outside the project's company is never reached" do
    other = Integration.create!(provider: :teams, company: create(:company), connected_by: create(:user), name: "Other",
                                status: :active)
    foreign = other.chat_conversations.create!(provider: "teams", external_id: "19:foreign@thread.tacv2", kind: "channel",
                                               service_url: TEAMS_SERVICE_URL, tenant_id: TEAMS_CUSTOMER_TENANT)

    result = run_tool(InternalTools::ChatPostMessage, text: "hi", conversation: foreign.external_id)

    assert_equal 1, result[:exit_code]
    assert_match(/No Teams conversation connected to this company is named/, result[:stderr])
  end

  test "a channel of the company's own install is reached only once it is connected" do
    other = ChatConversation.create!(integration: @teams, provider: "teams", external_id: "19:other@thread.tacv2",
                                     kind: "channel", name: "Reports", team_name: "Sales", service_url: TEAMS_SERVICE_URL,
                                     tenant_id: TEAMS_CUSTOMER_TENANT)

    refused = run_tool(InternalTools::ChatPostMessage, text: "hi", conversation: "Sales/Reports", new_thread: true)
    assert_equal 1, refused[:exit_code]
    assert_match(/Connect one in Aixle: Integrations → Microsoft Teams → Connect a channel/, refused[:stderr])

    ChatChannelConnection.create!(chat_conversation: other, company: @company)
    started = stub_request(:post, "#{TEAMS_SERVICE_URL}v3/conversations")
              .to_return(status: 201, body: { id: "19:other@thread.tacv2;messageid=1", activityId: "1" }.to_json)

    assert_equal 0, run_tool(InternalTools::ChatPostMessage, text: "hi", conversation: "Sales/Reports", new_thread: true)[:exit_code]
    assert_requested started
  end

  test "an Adaptive Card goes out as one; a clickable one, or Block Kit, is refused by name" do
    card = { "type" => "AdaptiveCard", "version" => "1.5", "body" => [ { "type" => "TextBlock", "text" => "Ready" } ] }
    stub_request(:post, @thread)
      .with(body: hash_including("attachments" => [ { "contentType" => "application/vnd.microsoft.card.adaptive", "content" => card } ]))
      .to_return(status: 201, body: { id: "1" }.to_json)

    assert_equal 0, run_tool(InternalTools::ChatPostMessage, text: "Ready", adaptive_card: card)[:exit_code]

    clicky = card.merge("actions" => [ { "type" => "Action.Submit", "title" => "Approve" } ])
    assert_match(/Action.Submit/, run_tool(InternalTools::ChatPostMessage, adaptive_card: clicky)[:stderr])
    assert_match(/`slack_blocks` is for Slack/,
                 run_tool(InternalTools::ChatPostMessage, slack_blocks: [ { "type" => "divider" } ])[:stderr])
  end

  test "a Teams throttle comes back as rate_limited with when to retry" do
    stub_request(:post, @thread).to_return(status: 429, headers: { "Retry-After" => "0" })

    result = run_tool(InternalTools::ChatPostMessage, text: "hi")

    assert_equal 1, result[:exit_code]
    assert_equal "rate_limited", JSON.parse(result[:stderr])["error"]
  end

  test "reading the Teams thread a run came from goes through Graph, oldest first" do
    base = "#{GRAPH}/teams/1b22f251-0000-4000-8000-000000000001/channels/19%3Aabc%40thread.tacv2/messages/1700000000001"
    stub_request(:get, base).to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: {
      id: "1700000000001", createdDateTime: "2026-10-06T10:00:00Z", from: { user: { id: OLO, displayName: "Olo" } },
      body: { contentType: "html", content: '<p>Can we ship &amp; tag? <a href="https://ci.example.com/runs/7?job=a&amp;b=1">Build #7</a></p>' }
    }.to_json)
    stub_request(:get, "#{base}/replies?%24top=30").to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: {
      value: [
        { id: "3", createdDateTime: "2026-10-06T10:02:00Z", from: { application: { displayName: "Aixle Flow" } },
          body: { contentType: "text", content: "On it" } },
        { id: "2", createdDateTime: "2026-10-06T10:01:00Z", from: { user: { id: ANA, displayName: "Ana" } },
          body: { contentType: "html", content: "<at>Aixle Flow</at>&nbsp;deploy" }, attachments: [ { name: "notes.pdf" } ] }
      ]
    }.to_json)

    result = run_tool(InternalTools::ChatReadThread, {})

    messages = JSON.parse(result[:stdout])["messages"]
    assert_equal [ "Can we ship & tag? Build #7 (https://ci.example.com/runs/7?job=a&b=1)", "Aixle Flow deploy", "On it" ],
                 messages.pluck("text")
    assert_equal [ false, false, true ], messages.pluck("bot")
    assert_equal [ [ "Olo", OLO ], [ "Ana", ANA ], [ "Aixle Flow", nil ] ], messages.pluck("from", "user_id")
    assert_equal [ "notes.pdf" ], messages.second["files"]
  end

  def stub_roster(user_id, name)
    stub_request(:get, "#{TEAMS_SERVICE_URL}v3/conversations/19%3Ateam%40thread.tacv2/members/#{user_id}")
      .to_return(status: 200, body: { id: "29:#{name.parameterize}", name: name, aadObjectId: user_id }.to_json)
  end

  def mention_of(name)
    { "type" => "mention", "text" => "<at>#{name}</at>", "mentioned" => { "id" => "29:#{name.parameterize}", "name" => name } }
  end

  test "a Teams reply mentions the people named, as the conversation's roster names them" do
    stub_roster(ANA, "Ana Lima")
    posted = stub_request(:post, @thread)
             .with(body: hash_including("text" => "<at>Ana Lima</at> Report ready", "entities" => [ mention_of("Ana Lima") ]))
             .to_return(status: 201, body: { id: "1700000000779" }.to_json)

    result = run_tool(InternalTools::ChatPostMessage, text: "Report ready", mentions: [ ANA ])

    assert_equal 0, result[:exit_code], result[:stderr]
    assert_requested posted
  end

  test "the starter of a Teams thread the run replied in is read from Graph, and Markdown keeps its own lines" do
    root = stub_request(:get, "#{GRAPH}/teams/1b22f251-0000-4000-8000-000000000001/channels/19%3Aabc%40thread.tacv2/messages/1700000000001")
           .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                      body: { id: "1700000000001", from: { user: { id: OLO, displayName: "Olo" } } }.to_json)
    stub_roster(ANA, "Ana Lima")
    stub_roster(OLO, "Olo Brockhouse")
    posted = stub_request(:post, @thread).with(body: hash_including(
      "text" => "<at>Ana Lima</at> <at>Olo Brockhouse</at>\n\n# Report\n- done",
      "entities" => [ mention_of("Ana Lima"), mention_of("Olo Brockhouse") ]
    )).to_return(status: 201, body: { id: "1700000000780" }.to_json)

    result = run_tool(InternalTools::ChatPostMessage, text: "# Report\n- done", mentions: [ ANA ], mention_thread_starter: true)

    assert_equal 0, result[:exit_code], result[:stderr]
    assert_requested root
    assert_requested posted
  end

  test "when the run's own message started the Teams thread, its sender is the starter" do
    session = session_for(Chat::TeamsProvider.run_context(TriggerEvent.new(data: {
      "provider" => "teams", "integration_id" => @teams.id, "conversation" => { "id" => "19:abc@thread.tacv2", "type" => "channel" },
      "thread_id" => "1700000000001", "message_id" => "1700000000001", "actor" => { "id" => OLO, "name" => "Olo" }
    })))
    stub_roster(OLO, "Olo Brockhouse")
    posted = stub_request(:post, @thread)
             .with(body: hash_including("text" => "<at>Olo Brockhouse</at> Done", "entities" => [ mention_of("Olo Brockhouse") ]))
             .to_return(status: 201, body: { id: "1700000000781" }.to_json)

    result = run_tool(InternalTools::ChatPostMessage, { text: "Done", mention_thread_starter: true }, session: session)

    assert_equal 0, result[:exit_code], result[:stderr]
    assert_requested posted
    assert_not_requested :get, %r{\A#{GRAPH}/}
  end

  test "a Teams mention of an id that is not a person's, or of someone outside the conversation, posts nothing" do
    stub_request(:get, "#{TEAMS_SERVICE_URL}v3/conversations/19%3Ateam%40thread.tacv2/members/#{ANA}")
      .to_return(status: 404, body: { error: { code: "MemberNotFoundInConversation" } }.to_json)

    malformed = run_tool(InternalTools::ChatPostMessage, text: "hi", mentions: [ "Ana Lima" ])
    outside = run_tool(InternalTools::ChatPostMessage, text: "hi", mentions: [ ANA ])
    unstarted = run_tool(InternalTools::ChatPostMessage, text: "hi", new_thread: true, mention_thread_starter: true)

    assert_match(/Not a Teams user id: Ana Lima/, malformed[:stderr])
    assert_match(/Not in this conversation, so not mentioned: #{ANA}/, outside[:stderr])
    assert_match(/A new thread has no starter yet/, unstarted[:stderr])
    assert_not_requested :post, %r{\A#{TEAMS_SERVICE_URL}v3/conversations}
  end

  test "a Teams 1:1 thread cannot be read back, and says so" do
    direct = ChatConversation.record_teams!(integration: @teams, activity: teams_activity(conversation_type: "personal"))
    session = session_for(Chat::TeamsProvider.run_context(TriggerEvent.new(data: {
      "provider" => "teams", "integration_id" => @teams.id, "conversation" => { "id" => direct.external_id, "type" => "direct" },
      "message_id" => "9", "raw_text" => "make a report"
    })))

    result = JSON.parse(run_tool(InternalTools::ChatReadThread, {}, session: session)[:stdout])

    assert_equal [ "make a report" ], result["messages"].pluck("text")
    assert_match(/no access to the history of a 1:1 chat/, result["note"])
  end

  test "editing and deleting a Teams message address it in its thread" do
    edited = stub_request(:put, "#{@thread}/1700000000777").to_return(status: 200, body: "{}")
    deleted = stub_request(:delete, "#{@thread}/1700000000777").to_return(status: 200, body: "")

    assert_equal 0, run_tool(InternalTools::ChatUpdateMessage, message_id: "1700000000777", text: "50%")[:exit_code]
    assert_equal 0, run_tool(InternalTools::ChatDeleteMessage, message_id: "1700000000777")[:exit_code]

    assert_requested edited
    assert_requested deleted
  end

  test "in Slack the same tools answer in the Slack thread, Markdown as a markdown block" do
    stub_slack_client!
    slack = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Acme", status: :active)
    slack.update!(credentials_data: { "bot_token" => "xoxb-1" })
    session = session_for({ "chat" => { "provider" => "slack", "conversation" => { "id" => "C1", "type" => "channel" },
                                        "thread_id" => "111.2", "integration_id" => slack.id } }, attached: [ slack ])

    result = run_tool(InternalTools::ChatPostMessage, { text: "**Done**" }, session: session)

    assert_equal 0, result[:exit_code], result[:stderr]
    posted = fake_slack.last_posted_message
    assert_equal [ "C1", "111.2", "**Done**" ], posted.values_at(:channel, :thread_ts, :text)
    assert_equal [ { "type" => "markdown", "text" => "**Done**" } ], posted[:blocks]
    assert_equal "slack", JSON.parse(result[:stdout])["provider"]
    assert_match(/adaptive_card` is for Microsoft Teams/,
                 run_tool(InternalTools::ChatPostMessage, { adaptive_card: { "type" => "AdaptiveCard" } }, session: session)[:stderr])
  end

  test "in Slack the thread's starter and the people named are mentioned, and the thread read gives their ids" do
    stub_slack_client!
    slack = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Acme", status: :active)
    slack.update!(credentials_data: { "bot_token" => "xoxb-1" })
    session = session_for({ "chat" => { "provider" => "slack", "conversation" => { "id" => "C1", "type" => "channel" },
                                        "thread_id" => "1700000000.000100", "message_id" => "1700000000.000300",
                                        "actor" => { "id" => "U0ASKER00" }, "integration_id" => slack.id } }, attached: [ slack ])

    result = run_tool(InternalTools::ChatPostMessage, { text: "**Done**", mentions: [ "U0ANA0000" ], mention_thread_starter: true },
                      session: session)

    assert_equal 0, result[:exit_code], result[:stderr]
    posted = fake_slack.last_posted_message
    assert_equal "<@U0ANA0000> <@U00USER000> **Done**", posted[:text]
    assert_equal [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "<@U0ANA0000> <@U00USER000>" } },
                   { "type" => "markdown", "text" => "**Done**" } ], posted[:blocks]
    assert_match(/Not a Slack user id: ana/, run_tool(InternalTools::ChatPostMessage, { text: "x", mentions: [ "ana" ] }, session: session)[:stderr])
    assert_equal 1, fake_slack.posted_messages.size

    read = JSON.parse(run_tool(InternalTools::ChatReadThread, {}, session: session)[:stdout])
    assert_equal [ "U00USER000", nil ], read["messages"].pluck("user_id")
  end

  test "Slack buttons go out, the message remembers its project and run, and a button nobody listens for is flagged" do
    stub_slack_client!
    slack = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Acme", status: :active)
    slack.update!(credentials_data: { "bot_token" => "xoxb-1" })
    channel = connect_chat_channel(company: @company, integration: slack, external_id: "C1", name: "reviews")
    session = session_for({ "chat" => { "provider" => "slack", "conversation" => { "id" => "C1", "type" => "channel" },
                                        "thread_id" => "111.2", "integration_id" => slack.id } }, attached: [ slack ])
    button = ->(id) { { "type" => "button", "action_id" => id, "value" => "pr=42", "text" => { "type" => "plain_text", "text" => id } } }
    blocks = [ { "type" => "actions", "block_id" => "review_42", "elements" => [ button.call("review_approve") ] } ]

    first = run_tool(InternalTools::ChatPostMessage, { text: "Review PR 42", slack_blocks: blocks }, session: session)

    assert_equal 0, first[:exit_code], first[:stderr]
    assert_equal blocks, fake_slack.last_posted_message[:blocks]
    assert_match(/No enabled button trigger in this project listens for `review_approve`/, JSON.parse(first[:stdout])["warning"])
    message = ChatMessage.find_by!(chat_conversation: channel, message_id: JSON.parse(first[:stdout])["message_id"])
    assert_equal [ @project.id, session.step_run.workflow_run_id ], [ message.project_id, message.workflow_run_id ]

    workflow = create(:workflow, scope: @project)
    create(:step, workflow: workflow, allow_non_interactive: true)
    create(:trigger_binding, project: @project, workflow: workflow, created_by: @user, event_type: Chat::ACTION_EVENT_TYPE,
                             chat_conversation: channel, filter_predicate: { "action.id" => "review_approve", "aixle_user_id" => @user.id })
    second = run_tool(InternalTools::ChatPostMessage, { text: "Review PR 42", slack_blocks: blocks }, session: session)
    assert_nil JSON.parse(second[:stdout])["warning"]

    refused = {
      [ { "type" => "actions", "elements" => [ { "type" => "static_select", "action_id" => "pick" } ] } ] => /only buttons work/,
      [ { "type" => "input", "element" => { "type" => "plain_text_input" } } ] => /`input` blocks are not supported/,
      [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "x" }, "accessory" => button.call("go") } ] => /accessory can only be an image/,
      [ { "type" => "actions", "elements" => [ button.call("go").except("action_id") ] } ] => /a button needs an `action_id`/
    }
    refused.each do |bad, message_pattern|
      assert_match message_pattern, run_tool(InternalTools::ChatPostMessage, { text: "x", slack_blocks: bad }, session: session)[:stderr]
    end
  end

  test "with two messengers connected and no chat origin, the provider must be named" do
    slack = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Acme", status: :active)

    result = run_tool(InternalTools::ChatPostMessage, { text: "hi" }, session: session_for({}, attached: [ @teams, slack ]))

    assert_match(/Name the messenger: pass `provider` \(slack or teams\)/, result[:stderr])
  end

  test "a Slack install the session was not given is not reached, and without any the tool says so" do
    stub_slack_client!
    slack = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Acme", status: :active)
    slack.update!(credentials_data: { "bot_token" => "xoxb-1" })

    result = run_tool(InternalTools::ChatPostMessage, { text: "hi", provider: "slack", conversation: "C1" },
                      session: session_for({}))

    assert_equal 1, result[:exit_code]
    assert_match(/is not a Slack channel connected to/, result[:stderr])
    assert_empty fake_slack.posted_messages
  end

  test "with two Slack workspaces attached, the origin wins, an integration_id picks one, and no id is ambiguous" do
    stub_slack_client!
    first = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "First", status: :active)
    second = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Second", status: :active)
    [ first, second ].each { |slack| slack.update!(credentials_data: { "bot_token" => "xoxb-#{slack.id}" }) }
    from_second = { "chat" => { "provider" => "slack", "conversation" => { "id" => "C2", "type" => "channel" },
                                "thread_id" => "1.2", "integration_id" => second.id } }

    originated = run_tool(InternalTools::ChatPostMessage, { text: "hi" }, session: session_for(from_second, attached: [ first, second ]))
    assert_equal 0, originated[:exit_code], originated[:stderr]

    gone = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Gone", status: :active)
    left = { "chat" => { "provider" => "slack", "conversation" => { "id" => "C9", "type" => "channel" },
                         "thread_id" => "1.2", "integration_id" => gone.id } }
    plain = session_for(left, attached: [ first, second ])
    ambiguous = run_tool(InternalTools::ChatPostMessage, { text: "hi", provider: "slack" }, session: plain)
    assert_equal 1, ambiguous[:exit_code]
    assert_match(/several Slack integrations: pass `integration_id`/, ambiguous[:stderr])

    outside = run_tool(InternalTools::ChatPostMessage, { text: "hi", provider: "slack", integration_id: 999_999_999 }, session: plain)
    assert_match(/is not a slack integration attached to this session/, outside[:stderr])
  end

  test "in a Teams-started run the origin conversation wins over an integration_id naming another install" do
    other = Integration.create!(provider: :teams, company: @company, connected_by: @user, name: "Fabrikam",
                                status: :active, settings: { "tenant_id" => SecureRandom.uuid })
    posted = stub_request(:post, @thread).to_return(status: 201, body: { id: "1700000000778" }.to_json)

    result = run_tool(InternalTools::ChatPostMessage, { text: "hi", integration_id: other.id },
                      session: session_for(@origin, attached: [ @teams, other ]))

    assert_equal 0, result[:exit_code], result[:stderr]
    assert_requested posted
  end

  test "the chat tools are offered wherever Slack or Teams is connected" do
    assert Tools::Context.for_project(@project).connected?(Chat::CAPABILITY)
    assert_includes Tool.active_integration_providers(@project), Chat::CAPABILITY

    @teams.update!(status: :inactive)
    assert_not Tools::Context.for_project(@project).connected?(Chat::CAPABILITY)
  end
end

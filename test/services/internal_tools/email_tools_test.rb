# frozen_string_literal: true

require "test_helper"

# email_reply and email_read_thread in a run an email started: who a reply
# reaches, when it is refused, and what the agent reads.
class InternalTools::EmailToolsTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user, name: "Deals")
    @inbox = create(:email_inbox, project: @project)
    @email = create(:email_message, email_inbox: @inbox, message_id: "root@example.com", from_address: "ada@example.com",
                                    to_addresses: [ @inbox.address, "bob@example.com" ], cc_addresses: [ "cy@example.com" ],
                                    subject: "Review the deck")
    @session = session_for(@email)
  end

  def session_for(email, config_items: [])
    workflow = create(:workflow, scope: @project, base_config_item_ids: config_items.map(&:id))
    context = { "email" => { "inbox_id" => email.email_inbox_id, "email_message_id" => email.id,
                             "thread_key" => email.thread_key, "inbox" => @inbox.address } }
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user, shared_context: context)
    step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: workflow))
    session = create(:terminal_session, :running, :agent_session, user: @user, project: @project,
                                                                  mode: "non_interactive", initial_prompt: "x")
    step_run.update!(terminal_session: session)
    session.reload
  end

  def run_tool(klass, session: @session, **params)
    klass.new(params: params, session: session).execute
  end

  test "a reply answers the sender in the thread, from the address" do
    result = nil
    assert_emails(1) { result = run_tool(InternalTools::EmailReply, text: "Looks good.") }

    assert_equal 0, result[:exit_code], result[:stderr]
    sent = ActionMailer::Base.deliveries.last
    assert_equal [ [ "ada@example.com" ], [ @inbox.address ], "Re: Review the deck" ], [ sent.to, sent.from, sent.subject ]
    assert_equal "Deals <#{@inbox.address}>", sent[:from].value
    assert_equal [ "root@example.com", "auto-replied" ], [ sent.in_reply_to, sent["Auto-Submitted"].value ]
    assert_match(/\Aflow\.[0-9a-f-]+@in\.flow\.test\z/, sent.message_id)
    assert_equal "Looks good.", sent.text_part.decoded.strip
    record = @inbox.email_messages.outbound.sole
    assert_equal [ "sent", "root@example.com", sent.message_id ], record.values_at(:status, :thread_key, :message_id)
    assert_equal sent.message_id, JSON.parse(result[:stdout])["message_id"]
  end

  test "a reply is sent formatted from its Markdown, next to the Markdown itself and its files" do
    text = "## Verdict\n\n- [Deck](https://example.com/a/very/long/path)"

    run_tool(InternalTools::EmailReply, text: text, files: [ { content: "a,b", filename: "numbers.csv" } ])

    sent = ActionMailer::Base.deliveries.last
    assert_equal text, sent.text_part.decoded.gsub("\r\n", "\n").strip
    html = Nokogiri::HTML5(sent.html_part.decoded)
    assert_equal [ "Verdict", "Deck", "https://example.com/a/very/long/path" ],
                 [ html.at_css("h2").text, html.at_css("li a").text, html.at_css("li a")["href"] ]
    assert_equal [ "numbers.csv" ], sent.attachments.map(&:filename)
  end

  test "through SES a reply carries the tag its delivery events come back with" do
    Settings.stubs(:email_reply).returns(Hashie::Mash.new(configuration_set: "replies"))

    run_tool(InternalTools::EmailReply, text: "Looks good.")

    sent = ActionMailer::Base.deliveries.last
    tag, token = sent["X-SES-MESSAGE-TAGS"].value.split("=", 2)
    assert_equal [ "replies", EmailTriggers::DeliveryEvents::TAG ], [ sent["X-SES-CONFIGURATION-SET"].value, tag ]
    assert_match(/\A[0-9a-f-]{36}\z/, token, "tag values may hold only letters, digits, - and _")
    EmailTriggers::DeliveryEvents.record("eventType" => "Delivery", "delivery" => { "recipients" => [ "ada@example.com" ] },
                                         "mail" => { "messageId" => "ses-1", "tags" => { EmailTriggers::DeliveryEvents::TAG => [ token ] } })
    assert_equal [ "delivered", "ses-1" ], @inbox.email_messages.outbound.sole.values_at(:status, :ses_message_id)
  end

  test "without a configuration set a reply carries no SES headers" do
    run_tool(InternalTools::EmailReply, text: "Looks good.")

    sent = ActionMailer::Base.deliveries.last
    assert_nil sent["X-SES-MESSAGE-TAGS"]
    assert_nil sent["X-SES-CONFIGURATION-SET"]
  end

  test "reply_all copies the other people, never another Flow address" do
    run_tool(InternalTools::EmailReply, text: "All of you.", reply_all: true)

    assert_equal [ "bob@example.com", "cy@example.com" ], ActionMailer::Base.deliveries.last.cc
  end

  test "a known secret never leaves in a reply" do
    item = create(:config_item, :secret, scope: @project, name: "API_TOKEN", value: "s3cr3t-value-123")

    run_tool(InternalTools::EmailReply, text: "the token is s3cr3t-value-123", session: session_for(@email, config_items: [ item ]))

    assert_not_includes ActionMailer::Base.deliveries.last.text_part.decoded, "s3cr3t-value-123"
    assert_not_includes ActionMailer::Base.deliveries.last.html_part.decoded, "s3cr3t-value-123"
  end

  test "an unauthenticated sender gets no reply: the address may be forged" do
    @email.update!(authenticated: false)

    result = nil
    assert_no_emails { result = run_tool(InternalTools::EmailReply, text: "hi") }

    assert_equal 1, result[:exit_code]
    assert_match(/not authenticated/, result[:stderr])
  end

  test "a run sends at most five emails, and a paused address none" do
    EmailTriggers::ReplySender::PER_RUN.times { run_tool(InternalTools::EmailReply, text: "again") }
    sixth = run_tool(InternalTools::EmailReply, text: "once more")
    assert_match(/already sent 5 emails/, sixth[:stderr])

    @inbox.pause_replies!("bounces")
    paused = run_tool(InternalTools::EmailReply, text: "hi", session: session_for(@email))
    assert_match(/paused/, paused[:stderr])
  end

  test "a run no email started has no thread to answer" do
    workflow = create(:workflow, scope: @project)
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user)
    session = create(:terminal_session, :running, :agent_session, user: @user, project: @project,
                                                                  mode: "non_interactive", initial_prompt: "x")
    create(:step_run, workflow_run: run, step: create(:step, workflow: workflow)).update!(terminal_session: session)

    assert_match(/not started by an email/, run_tool(InternalTools::EmailReply, text: "hi", session: session.reload)[:stderr])
  end

  test "the thread reads oldest first, what came in and what went out, without dropped mail" do
    run_tool(InternalTools::EmailReply, text: "Looks good.")
    create(:email_message, email_inbox: @inbox, thread_key: "root@example.com", status: "dropped", drop_reason: "spam")
    create(:email_message, email_inbox: @inbox, thread_key: "root@example.com", text: "Thanks!",
                           created_at: 1.minute.from_now)

    result = JSON.parse(run_tool(InternalTools::EmailReadThread)[:stdout])

    assert_equal @inbox.address, result["address"]
    assert_equal [ [ "received", "Please review the attached deck." ], [ "sent", "Looks good." ], [ "received", "Thanks!" ] ],
                 result["messages"].map { |m| m.values_at("direction", "text") }
  end
end

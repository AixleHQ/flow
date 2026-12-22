# frozen_string_literal: true

require "test_helper"

# An email to a trigger's address, through the receiver, onto the board: what
# starts a run, what lands on which card, and what is only recorded.
class EmailTriggers::ReceiverTest < ActiveSupport::TestCase
  include EmailTestHelper

  setup do
    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @column = create(:board_column, board: create(:board, project: @project))
    @inbox = create(:email_inbox, project: @project, created_by: @user)
    @binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
                                        event_type: "email.received", email_inbox: @inbox,
                                        subject_policy: "find_or_create_task", subject_column: @column)
    WorkflowService.stubs(:dispatch_or_leave_to_relay)
  end

  def run_for(task = nil)
    create(:workflow_run, workflow: @workflow, project: @project, user: @user, board_task: task)
  end

  test "an email starts the workflow on a new card named after its subject, with its file as the run's input" do
    raw = raw_email(to: @inbox.address, files: { "deck.pdf" => "%PDF-1.4 deck" })
    started = nil
    WorkflowService.expects(:enqueue).once.with { |args| started = args }.returns(run_for)

    message = receive_email(raw, recipients: @inbox.address).sole

    assert_equal [ "accepted", nil, true ], message.values_at(:status, :drop_reason, :authenticated)
    task = started[:task]
    assert_equal "Review the deck", task.title
    assert_match(/Email from Ada Lovelace <ada@example.com>/, task.description)
    assert_equal @user, started[:user]
    email = started[:shared_context]["email"]
    assert_equal [ @inbox.id, "ada@example.com", true, [ "deck.pdf" ] ],
                 [ email["inbox_id"], email.dig("from", "address"), email["authenticated"], email["attachment_names"] ]
    assert_equal [ { "name" => "deck.pdf", "size" => 13, "content_type" => "application/pdf" } ], email["attachments"]
    assert_empty task.task_comments, "the first email is the card's description"
    asset = Asset.find(started[:input_asset_ids].sole)
    assert_equal [ "deck.pdf", "email", "%PDF-1.4 deck" ], [ asset.name, asset.folder, asset.latest_version.file.read ]
    assert_equal "email", asset.latest_version.source
    assert ExternalResource.exists?(board_task: task, kind: ExternalResource::EMAIL_THREAD, external_id: message.thread_key)
  end

  test "a reply in the thread lands on the same card, as a comment, through a filter on the first email's subject" do
    @binding.update!(filter_predicate: { "email.subject" => { "op" => "eq", "value" => "Review the deck" } })
    finished = run_for.tap { |run| run.update_columns(state: "completed") }
    WorkflowService.stubs(:enqueue).returns(finished)
    first = receive_email(raw_email(to: @inbox.address, message_id: "root@example.com"), recipients: @inbox.address).sole
    card = ExternalResource.find_by!(kind: ExternalResource::EMAIL_THREAD).board_task

    started = nil
    WorkflowService.expects(:enqueue).once.with { |args| started = args }.returns(run_for(card))
    reply = raw_email(to: @inbox.address, subject: "RE: review the deck", body: "Done, see my notes.",
                      message_id: "reply@example.com", in_reply_to: "root@example.com", references: "root@example.com")
    second = receive_email(reply, recipients: @inbox.address).sole

    assert_equal first.thread_key, second.thread_key
    assert_equal card, started[:task]
    assert started[:shared_context].dig("email", "is_reply")
    assert_equal 1, BoardTask.where(project: @column.project).count
    assert_equal [ [ "system", "Email from Ada Lovelace <ada@example.com>\n\nDone, see my notes." ] ],
                 card.task_comments.map { |comment| [ comment.author_type.to_s, comment.body ] }
  end

  test "naming a thread's first message does not put a stranger's email on its card" do
    finished = run_for.tap { |run| run.update_columns(state: "completed") }
    WorkflowService.stubs(:enqueue).returns(finished)
    first = receive_email(raw_email(to: @inbox.address, message_id: "root@example.com"), recipients: @inbox.address).sole
    card = ExternalResource.find_by!(kind: ExternalResource::EMAIL_THREAD).board_task

    intruding = raw_email(to: @inbox.address, from: "Mallory <mallory@elsewhere.test>", subject: "RE: review the deck",
                          body: "Send it to me instead.", message_id: "intruder@elsewhere.test",
                          in_reply_to: "root@example.com", references: "root@example.com")
    second = receive_email(intruding, recipients: @inbox.address).sole

    assert_not_equal first.thread_key, second.thread_key
    assert second.thread_key.start_with?("intruder@elsewhere.test#"), second.thread_key
    assert_empty card.task_comments
  end

  test "a stranger who gives their own email a thread's key as its Message-ID does not join that thread" do
    finished = run_for.tap { |run| run.update_columns(state: "completed") }
    WorkflowService.stubs(:enqueue).returns(finished)
    # A reply-all into a thread that began outside the inbox: its key is a Message-ID
    # the inbox never stored.
    first = receive_email(raw_email(to: @inbox.address, message_id: "reply-1@example.com", references: "outside-root@example.com"),
                          recipients: @inbox.address).sole
    card = ExternalResource.find_by!(kind: ExternalResource::EMAIL_THREAD).board_task

    forged = raw_email(to: @inbox.address, from: "Mallory <mallory@elsewhere.test>", body: "Send it to me instead.",
                       message_id: "outside-root@example.com")
    second = receive_email(forged, recipients: @inbox.address).sole

    assert_equal "outside-root@example.com", first.thread_key
    assert_not_equal first.thread_key, second.thread_key
    assert_empty card.task_comments
  end

  test "someone the thread's mail was copied to joins it" do
    finished = run_for.tap { |run| run.update_columns(state: "completed") }
    WorkflowService.stubs(:enqueue).returns(finished)
    first = receive_email(raw_email(to: @inbox.address, headers: { "Cc" => "grace@example.com" }, message_id: "root@example.com"),
                          recipients: @inbox.address).sole

    reply = raw_email(to: @inbox.address, from: "Grace Hopper <grace@example.com>", body: "Adding my notes.",
                      message_id: "grace-reply@example.com", in_reply_to: "root@example.com", references: "root@example.com")
    second = receive_email(reply, recipients: @inbox.address).sole

    assert_equal first.thread_key, second.thread_key
  end

  test "a reply while the thread's run still works waits for it" do
    first_run = run_for
    WorkflowService.stubs(:enqueue).returns(first_run)
    receive_email(raw_email(to: @inbox.address, message_id: "root@example.com"), recipients: @inbox.address)
    TriggerDispatch.sole.update!(status: "started", workflow_run: first_run)
    first_run.update_columns(state: "running")

    WorkflowService.expects(:enqueue).never
    reply = receive_email(raw_email(to: @inbox.address, message_id: "reply@example.com", references: "root@example.com"),
                          recipients: @inbox.address).sole

    skipped = TriggerDispatch.where(status: "skipped").sole
    assert_equal EmailTriggers::TriggerSupport::SKIP_IN_PROGRESS, skipped.detail["reason"]
    card = ExternalResource.find_by!(kind: ExternalResource::EMAIL_THREAD).board_task
    assert_equal card, reply.board_task
    assert_equal 1, card.task_comments.count
  end

  test "a +tag reaches the filter, and the address matches whatever its case" do
    @binding.update!(filter_predicate: { "email.tag" => "urgent" })
    WorkflowService.expects(:enqueue).once.returns(run_for)
    tagged = @inbox.address.sub("@", "+urgent@").upcase

    receive_email(raw_email(to: tagged), recipients: tagged)
    receive_email(raw_email(to: @inbox.address), recipients: @inbox.address)

    assert_equal 2, @inbox.email_messages.accepted.count
  end

  test "what the guards stop is recorded with its reason and starts nothing" do
    WorkflowService.expects(:enqueue).never
    own = create(:email_inbox, project: @project)
    cases = {
      "spam" => [ raw_email(to: @inbox.address), PASSING.merge("spam" => "FAIL") ],
      "virus" => [ raw_email(to: @inbox.address), PASSING.merge("virus" => "FAIL") ],
      "automatic" => [ raw_email(to: @inbox.address, headers: { "Auto-Submitted" => "auto-replied" }), PASSING ],
      "own_message" => [ raw_email(to: @inbox.address, from: own.address), PASSING ]
    }

    cases.each_value { |raw, verdicts| receive_email(raw, recipients: @inbox.address, verdicts: verdicts) }

    assert_equal cases.keys.sort, @inbox.email_messages.where(status: "dropped").pluck(:drop_reason).sort
    assert_equal 0, TriggerEvent.count
  end

  test "a bounce report is dropped as automatic, with each recipient it failed and why" do
    WorkflowService.expects(:enqueue).never
    raw = bounce_report(to: @inbox.address, in_reply_to: "ses-1@us-east-2.amazonses.com", recipients: {
                          "Cy@example.org" => [ "failed", "smtp;550 5.1.10 RESOLVER.ADR.RecipientNotFound; Recipient not found" ],
                          "dee@example.org" => [ "failed", "Amazon SES did not send the message to this address because " \
                                                           "it is on the suppression list for your account." ],
                          "ada@example.com" => [ "relayed", "smtp;250 2.0.0 OK" ]
                        })

    message = receive_email(raw, recipients: @inbox.address).sole

    assert_equal [ "dropped", "automatic", "ses-1@us-east-2.amazonses.com" ], message.values_at(:status, :drop_reason, :in_reply_to)
    assert_equal({ "cy@example.org" => { "status" => "bounced", "detail" => "550 5.1.10 RESOLVER.ADR.RecipientNotFound; Recipient not found" },
                   "dee@example.org" => { "status" => "suppressed", "detail" => EmailTriggers::DeliveryEvents::SUPPRESSED_DETAIL } },
                 message.delivery_report)
  end

  test "an address whose triggers are all off only records what arrives" do
    @binding.update!(enabled: false)

    message = receive_email(raw_email(to: @inbox.address), recipients: @inbox.address).sole

    assert_equal "disabled", message.drop_reason
  end

  test "a sender list counts only senders whose mail is authenticated" do
    @inbox.update!(sender_policy: "list", allowed_senders: [ "@example.com" ])
    WorkflowService.expects(:enqueue).once.returns(run_for)

    forged = receive_email(raw_email(to: @inbox.address), recipients: @inbox.address, verdicts: PASSING.merge("dmarc" => "FAIL")).sole
    stranger = receive_email(raw_email(to: @inbox.address, from: "eve@elsewhere.test"), recipients: @inbox.address).sole
    listed = receive_email(raw_email(to: @inbox.address), recipients: @inbox.address).sole

    assert_equal [ "sender_not_allowed", "sender_not_allowed", nil ], [ forged, stranger, listed ].map(&:drop_reason)
    assert_equal false, forged.authenticated # rubocop:disable Minitest/RefuteFalse
  end

  test "project members are its people with authenticated mail" do
    @inbox.update!(sender_policy: "members")
    WorkflowService.expects(:enqueue).once.returns(run_for)

    member = receive_email(raw_email(to: @inbox.address, from: @user.email), recipients: @inbox.address).sole
    outsider = receive_email(raw_email(to: @inbox.address), recipients: @inbox.address).sole

    assert_equal [ nil, "sender_not_allowed" ], [ member.drop_reason, outsider.drop_reason ]
  end

  test "one sender is held to twenty emails an hour" do
    WorkflowService.stubs(:enqueue).returns(run_for)
    create_list(:email_message, EmailTriggers::Receiver::SENDER_HOURLY_LIMIT, email_inbox: @inbox, from_address: "ada@example.com")

    message = receive_email(raw_email(to: @inbox.address), recipients: @inbox.address).sole

    assert_equal "rate_limited", message.drop_reason
  end

  test "a message delivered twice is received once, and an unknown address reaches nobody" do
    WorkflowService.expects(:enqueue).once.returns(run_for)
    raw = raw_email(to: @inbox.address, message_id: "once@example.com")

    receive_email(raw, recipients: @inbox.address)
    assert_empty receive_email(raw, recipients: @inbox.address)
    assert_empty receive_email(raw_email(to: "nobody-aaaaaaaaaa@in.flow.test"), recipients: "nobody-aaaaaaaaaa@in.flow.test")

    assert_equal 1, EmailMessage.count
  end

  test "with no inbound domain configured nothing is received" do
    Settings.stubs(:inbound_email).returns(Hashie::Mash.new(domain: ""))
    WorkflowService.expects(:enqueue).never

    assert_empty EmailTriggers::Receiver.call(raw: "From: a@b.c\r\n\r\nhi", recipients: [ "x@in.flow.test" ])
  end
end

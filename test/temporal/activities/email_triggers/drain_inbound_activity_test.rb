# frozen_string_literal: true

require "test_helper"

# What SES puts on the inbound queue, through SQS and S3 on the wire: a received
# email becomes a run, a reply's bounce pauses nothing on its own but is recorded.
class Activities::EmailTriggers::DrainInboundActivityTest < ActiveSupport::TestCase
  include TemporalActivityHelper
  include EmailTestHelper

  QUEUE_URL = "https://sqs.us-east-1.amazonaws.com/111122223333/inbound-email-test"
  AWS_CHAIN_ENV = { "AWS_ACCESS_KEY_ID" => "AKIAPODIDENTITY", "AWS_SECRET_ACCESS_KEY" => "pod-secret" }.freeze

  setup do
    @restore_env = AWS_CHAIN_ENV.keys.to_h { |key| [ key, ENV.fetch(key, nil) ] }
    ENV.update(AWS_CHAIN_ENV)

    company = create(:company)
    @user = create(:user, company: company)
    @project = create(:project, company: company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @inbox = create(:email_inbox, project: @project, created_by: @user)
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "email.received",
                             email_inbox: @inbox)
    WorkflowService.stubs(:dispatch_or_leave_to_relay)
  end

  teardown do
    @restore_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  test "a received email is read from the bucket SES named and starts the workflow" do
    raw = raw_email(to: @inbox.address, message_id: "from-ses@example.com")
    s3 = stub_request(:get, %r{inbound-email-test\.s3[.a-z0-9-]*\.amazonaws\.com/inbound/ses-1})
         .to_return(status: 200, body: raw)
    stub_receive([ { "MessageId" => "m-1", "ReceiptHandle" => "h-1", "Body" => received_notification("inbound/ses-1").to_json } ])
    deletes = stub_delete
    WorkflowService.expects(:enqueue).once.returns(create(:workflow_run, workflow: @workflow, project: @project, user: @user))

    result = run_activity(Activities::EmailTriggers::DrainInboundActivity.new)

    assert_equal({ read: 1 }, result)
    assert_requested s3
    assert_requested deletes
    message = @inbox.email_messages.sole
    assert_equal [ "accepted", "ses-message-1", { "storage" => "s3", "bucket" => "inbound-email-test", "key" => "inbound/ses-1" } ],
                 message.values_at(:status, :ses_message_id, :raw_location)
    assert_equal "PASS", message.verdicts["dmarc"]
  end

  test "an object in another bucket is never read" do
    stub_receive([ { "MessageId" => "m-1", "ReceiptHandle" => "h-1",
                     "Body" => received_notification("inbound/x", bucket: "someone-elses").to_json } ])
    deletes = stub_delete

    run_activity(Activities::EmailTriggers::DrainInboundActivity.new)

    assert_equal 0, EmailMessage.count
    assert_requested deletes
  end

  test "a bounce of a reply marks it, inside an SNS envelope or not" do
    sent = create(:email_message, email_inbox: @inbox, direction: "out", status: "sent",
                                  message_id: EmailTriggers::ReplySender.message_id("token-1"))
    bounce = { "eventType" => "Bounce", "bounce" => { "bounceType" => "Permanent" },
               "mail" => { "messageId" => "ses-out-1", "tags" => { EmailTriggers::DeliveryEvents::TAG => [ "token-1" ] } } }
    envelope = { "Type" => "Notification", "Message" => bounce.to_json }
    stub_receive([ { "MessageId" => "m-1", "ReceiptHandle" => "h-1", "Body" => envelope.to_json } ])
    stub_delete

    run_activity(Activities::EmailTriggers::DrainInboundActivity.new)

    assert_equal [ "bounced", "ses-out-1" ], sent.reload.values_at(:status, :ses_message_id)
  end

  test "with no inbound domain it reads nothing" do
    Settings.stubs(:inbound_email).returns(Hashie::Mash.new(domain: "", queue_url: QUEUE_URL))

    assert_equal({ read: 0 }, run_activity(Activities::EmailTriggers::DrainInboundActivity.new))
  end

  private

  def received_notification(key, bucket: "inbound-email-test")
    {
      "notificationType" => "Received",
      "mail" => { "messageId" => "ses-message-1", "source" => "ada@example.com", "destination" => [ @inbox.address ] },
      "receipt" => {
        "recipients" => [ @inbox.address ],
        "spamVerdict" => { "status" => "PASS" }, "virusVerdict" => { "status" => "PASS" },
        "spfVerdict" => { "status" => "PASS" }, "dkimVerdict" => { "status" => "PASS" },
        "dmarcVerdict" => { "status" => "PASS" },
        "action" => { "type" => "S3", "topicArn" => "arn:aws:sns:us-east-1:111122223333:inbound", "bucketName" => bucket,
                      "objectKeyPrefix" => "inbound/", "objectKey" => key }
      }
    }
  end

  def stub_receive(messages)
    stub_request(:post, QUEUE_URL)
      .with(headers: { "X-Amz-Target" => "AmazonSQS.ReceiveMessage" })
      .to_return({ status: 200, body: { "Messages" => messages }.to_json, headers: json_headers },
                 { status: 200, body: { "Messages" => [] }.to_json, headers: json_headers })
  end

  def stub_delete
    stub_request(:post, QUEUE_URL)
      .with(headers: { "X-Amz-Target" => "AmazonSQS.DeleteMessage" })
      .to_return(status: 200, body: "{}", headers: json_headers)
  end

  def json_headers = { "Content-Type" => "application/x-amz-json-1.0" }
end

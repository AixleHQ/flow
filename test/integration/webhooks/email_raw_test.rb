# frozen_string_literal: true

require "test_helper"

# A self-hoster's mail server posts the raw message; it is stored and received
# in a job, and only with the operator's token.
class Webhooks::EmailRawTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include EmailTestHelper

  setup do
    Settings.stubs(:inbound_email).returns(
      Hashie::Mash.new(domain: "in.flow.test", ingress: "raw", raw_token: "raw-token", trusted_authserv_id: "mx.flow.test")
    )
    company = create(:company)
    user = create(:user, company: company)
    project = create(:project, company: company, owner: user)
    @inbox = create(:email_inbox, project: project)
    create(:trigger_binding, project: project, workflow: create(:workflow, scope: project), created_by: user,
                             event_type: "email.received", email_inbox: @inbox)
  end

  def post_raw(raw, token: "raw-token", recipients: nil)
    headers = { "Content-Type" => "message/rfc822", "Authorization" => "Bearer #{token}" }
    headers["X-Envelope-To"] = recipients if recipients
    post "/webhooks/email/raw", params: raw, headers: headers
  end

  test "a message with the token is stored and received, its verdicts read from the trusted MTA" do
    raw = raw_email(to: @inbox.address, headers: { "Authentication-Results" => "mx.flow.test; dkim=pass header.d=example.com; dmarc=pass" })
    WorkflowService.stubs(:enqueue).returns(nil)

    perform_enqueued_jobs(only: EmailTriggers::ReceiveRawJob) { post_raw(raw, recipients: @inbox.address) }

    assert_response :accepted
    message = @inbox.email_messages.sole
    assert_equal [ true, "shrine" ], [ message.authenticated, message.raw_location["storage"] ]
  end

  test "without the token, or with SES as the ingress, nothing is taken" do
    post_raw(raw_email(to: @inbox.address), token: "wrong")
    assert_response :unauthorized

    Settings.stubs(:inbound_email).returns(Hashie::Mash.new(domain: "in.flow.test", ingress: "ses", raw_token: "raw-token"))
    post_raw(raw_email(to: @inbox.address))
    assert_response :not_found

    assert_no_enqueued_jobs(only: EmailTriggers::ReceiveRawJob)
  end

  test "with no envelope the headers name the recipients, and a message for nobody is not kept" do
    WorkflowService.stubs(:enqueue).returns(nil)

    perform_enqueued_jobs(only: EmailTriggers::ReceiveRawJob) do
      post_raw(raw_email(to: @inbox.address))
      post_raw(raw_email(to: "someone@elsewhere.test"))
    end

    assert_equal 1, EmailMessage.count
  end
end

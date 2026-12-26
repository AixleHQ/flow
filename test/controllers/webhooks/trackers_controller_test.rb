# frozen_string_literal: true

require "test_helper"

class Webhooks::TrackersControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    with_jira_oauth_app
    @integration = create(:integration, :jira, :active)
    @subscription = create(:tracker_subscription, integration: @integration, strategy: "manual", secret: "s3cret")
  end

  def issue_created(id: "10100")
    { webhookEvent: "jira:issue_created", timestamp: 1_727_690_400_000, user: { accountId: "557058:ada" },
      issue: { id: id, key: "ENG-1", self: "https://acme.atlassian.net/rest/api/2/issue/#{id}",
               fields: { project: { id: "10000", key: "ENG" } } } }
  end

  def signed_headers(raw, secret: "s3cret", delivery: "d-1")
    { "CONTENT_TYPE" => "application/json", "X-Atlassian-Webhook-Identifier" => delivery,
      "X-Hub-Signature" => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, raw)}" }
  end

  test "a signed admin webhook is recorded once and processed out of the request" do
    raw = issue_created.to_json

    assert_enqueued_with(job: Trackers::ProcessDeliveryJob) do
      post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)
    end
    post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)

    assert_response :ok
    delivery = TrackerDelivery.sole
    assert_equal [ "d-1", "issue_created", "10100" ],
                 [ delivery.dedup_key, delivery.notifications.sole["kind"], delivery.notification_objects.sole.issue_id ]
    assert_equal "active", @subscription.reload.status
    assert_not_nil @subscription.last_event_at
  end

  test "a wrong signature, an unknown endpoint and a disabled subscription are refused" do
    raw = issue_created.to_json

    post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw, secret: "guess")
    assert_response :unauthorized
    post "/webhooks/trackers/nope", params: raw, headers: signed_headers(raw)
    assert_response :not_found
    @subscription.update!(status: "disabled")
    post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)
    assert_response :not_found

    assert_equal 0, TrackerDelivery.count
  end

  test "an event about nothing a trigger can use is acknowledged and dropped" do
    raw = issue_created.merge(webhookEvent: "jira:issue_deleted").to_json

    post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)

    assert_response :ok
    assert_equal 0, TrackerDelivery.count
  end

  test "an app webhook is routed by the webhook ids it matched" do
    oauth = create(:integration, :jira_oauth, :active)
    subscription = create(:tracker_subscription, integration: oauth, strategy: "api", provider_subscription_id: "4001")
    raw = issue_created.merge(matchedWebhookIds: [ 4001 ]).to_json
    token = JSON::JWT.new(exp: 5.minutes.from_now.to_i).sign("jira-app-secret", :HS256).to_s

    post "/webhooks/trackers/app/jira", params: raw, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token}" }
    assert_response :ok
    post "/webhooks/trackers/app/jira", params: raw, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer forged" }
    assert_response :unauthorized

    assert_equal [ subscription.id ], TrackerDelivery.pluck(:tracker_subscription_id)
  end

  test "an app webhook that matches several subscriptions marks them all heard in one write" do
    subscriptions = %w[4001 4002 4003].map do |id|
      create(:tracker_subscription, integration: create(:integration, :jira_oauth, :active), strategy: "api",
                                    provider_subscription_id: id)
    end
    raw = issue_created.merge(matchedWebhookIds: [ 4001, 4002, 4003 ]).to_json
    token = JSON::JWT.new(exp: 5.minutes.from_now.to_i).sign("jira-app-secret", :HS256).to_s
    updates = 0
    counter = ->(*, payload) { updates += 1 if payload[:sql].start_with?('UPDATE "tracker_subscriptions"') }

    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      post "/webhooks/trackers/app/jira", params: raw, headers: { "CONTENT_TYPE" => "application/json", "Authorization" => "Bearer #{token}" }
    end

    assert_response :ok
    assert_equal 1, updates
    assert subscriptions.all? { |subscription| subscription.reload.last_event_at.present? }
  end

  test "a subscription heard from within the last minute is not written again" do
    @subscription.update_columns(status: "active", last_event_at: 10.seconds.ago)
    heard_at = @subscription.reload.last_event_at
    raw = issue_created.to_json

    post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)

    assert_response :ok
    assert_equal 1, TrackerDelivery.count
    assert_equal heard_at, @subscription.reload.last_event_at
  end

  test "a subscription that is not active yet is marked active however recently it was heard from" do
    @subscription.update_columns(status: "pending", last_event_at: 10.seconds.ago)
    heard_at = @subscription.reload.last_event_at
    raw = issue_created.to_json

    post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)

    assert_response :ok
    assert_equal "active", @subscription.reload.status
    assert_operator @subscription.last_event_at, :>, heard_at
  end

  test "a delivery is recorded before its subscription is marked heard" do
    raw = issue_created.to_json
    statements = []
    collector = ->(*, payload) { statements << payload[:sql] }

    ActiveSupport::Notifications.subscribed(collector, "sql.active_record") do
      post "/webhooks/trackers/#{@subscription.endpoint_token}", params: raw, headers: signed_headers(raw)
    end

    assert_response :ok
    recorded = statements.index { |sql| sql.start_with?('INSERT INTO "tracker_deliveries"') }
    marked = statements.index { |sql| sql.start_with?('UPDATE "tracker_subscriptions"') }
    assert_not_nil recorded
    assert_not_nil marked
    assert_operator recorded, :<, marked
  end

  def linear_issue_update(timestamp: (Time.current.to_f * 1000).to_i)
    { type: "Issue", action: "update", organizationId: FakeLinear::Api::ORGANIZATION, webhookTimestamp: timestamp,
      createdAt: "2026-10-01T10:00:00.000Z", actor: { id: "u-ada", name: "Ada" },
      data: { id: FakeLinear::Api::ISSUE_1, teamId: FakeLinear::Api::ENG, stateId: "st-ready", state: { name: "Ready for AI" },
              updatedAt: "2026-10-01T10:00:00.000Z" },
      updatedFrom: { stateId: "st-backlog" } }
  end

  def linear_headers(raw, secret, delivery: "ld-1")
    { "CONTENT_TYPE" => "application/json", "Linear-Delivery" => delivery, "Linear-Signature" => linear_signature(raw, secret) }
  end

  test "a team webhook of an API-key Linear connection is authenticated with its subscription's secret" do
    linear = create(:integration, :linear, :active)
    subscription = linear.tracker_subscriptions.create!(strategy: "api", status: "active", external_scope_id: FakeLinear::Api::ENG, secret: "team-secret")
    raw = linear_issue_update.to_json

    assert_enqueued_with(job: Trackers::ProcessDeliveryJob) do
      post "/webhooks/trackers/#{subscription.endpoint_token}", params: raw, headers: linear_headers(raw, "team-secret")
    end
    post "/webhooks/trackers/#{subscription.endpoint_token}", params: raw, headers: linear_headers(raw, "wrong")

    assert_response :unauthorized
    delivery = TrackerDelivery.sole
    assert_equal [ "ld-1", [ "status" ] ], [ delivery.dedup_key, delivery.notification_objects.sole.changes.pluck(:field) ]
  end

  test "the Linear app's webhook reaches the workspace's OAuth connections, and a replayed one is refused" do
    with_linear_oauth_app
    linear = create(:integration, :linear_oauth, :active)
    subscription = linear.tracker_subscriptions.create!(strategy: "app", status: "active")
    raw = linear_issue_update.to_json
    stale = linear_issue_update(timestamp: ((Time.current - 5.minutes).to_f * 1000).to_i).to_json

    post "/webhooks/trackers/app/linear", params: stale, headers: linear_headers(stale, "linear-app-webhook-secret")
    assert_response :unauthorized

    post "/webhooks/trackers/app/linear", params: raw, headers: linear_headers(raw, "linear-app-webhook-secret")
    assert_response :ok
    assert_equal subscription, TrackerDelivery.sole.tracker_subscription
  end

  test "an Aixle Flow app event is authenticated by its project's secret" do
    youtrack = create(:integration, :youtrack, :active)
    subscription = Trackers::Youtrack::Subscriptions.new(youtrack).ensure!.find { |s| s.external_scope_id == FakeYoutrack::Api::APP }
    created = youtrack_event("issue_created").to_json
    headers = ->(token) { { "CONTENT_TYPE" => "application/json", "X-Aixle-Token" => token } }

    post "/webhooks/trackers/#{subscription.endpoint_token}", params: created, headers: headers.call("u" * 64)
    assert_response :unauthorized
    post "/webhooks/trackers/#{subscription.endpoint_token}", params: created, headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :unauthorized
    assert_enqueued_with(job: Trackers::ProcessDeliveryJob) do
      post "/webhooks/trackers/#{subscription.endpoint_token}", params: created, headers: headers.call(subscription.secret)
    end
    post "/webhooks/trackers/#{subscription.endpoint_token}", params: created, headers: headers.call(subscription.secret)
    assert_response :ok

    assert_equal [ "issue_created", "APP-1", FakeYoutrack::Api::APP ],
                 TrackerDelivery.sole.notifications.sole.values_at("kind", "issue_id", "scope_id")
    assert_equal "active", subscription.reload.status
  end

  test "GitLab board moves are told apart by their delivery, since a label change leaves updated_at alone" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    Gitlab::AppConfig.stubs(:webhooks_enabled?).returns(true)
    stub_gitlab_tracker!.add_issue(iid: 1, title: "It breaks", labels: [ "Doing" ])
    gitlab = gitlab_tracker_integration
    Trackers::Provisioning.ensure_for!(gitlab)
    create(:trigger_binding, project: gitlab.project, workflow: create(:workflow, scope: gitlab.project),
                             created_by: gitlab.project.owner, event_type: "tracker.comment.created")
    subscription = Trackers::Gitlab::Subscriptions.new(gitlab).ensure!.first
    move = lambda do |from, to, key|
      raw = { object_kind: "issue", user: { id: 11, username: "ada" },
              object_attributes: { project_id: FakeGitlab::TrackerApi::PROJECT.to_i, iid: 1, action: "update", state: "opened",
                                   updated_at: "2026-10-20 03:46:31 UTC" },
              changes: { labels: { previous: [ { title: from } ], current: [ { title: to } ] } } }.to_json
      post "/webhooks/trackers/#{subscription.endpoint_token}", params: raw,
           headers: { "CONTENT_TYPE" => "application/json", "X-Gitlab-Token" => subscription.secret, "Idempotency-Key" => key }
    end

    perform_enqueued_jobs do
      move.call("Ready for AI", "Doing", "k-1")
      move.call("Doing", "Ready for AI", "k-2")
      move.call("Ready for AI", "Doing", "k-3")
      move.call("Ready for AI", "Doing", "k-3")
    end

    assert_equal [ "Doing", "Ready for AI", "Doing" ],
                 TriggerEvent.where(event_type: "tracker.issue.status_changed").order(:id).map { |e| e.data.dig("change", "to", "name") }
  end
end

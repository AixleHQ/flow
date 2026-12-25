# frozen_string_literal: true

require "test_helper"

# The row lock is held on another connection, which sees only committed rows, so
# this test opts out of the transactional wrapper and cleans up after itself.
class Webhooks::TrackersControllerConcurrencyTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  self.use_transactional_tests = false

  WAIT = 5

  setup do
    with_linear_oauth_app
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @projects = create_list(:project, 3, owner: @user, company: @company)
    @integrations = @projects.map do |project|
      create(:integration, :linear_oauth, :active, company: @company, project: project, connected_by: @user)
    end
    @subscriptions = @integrations.map do |integration|
      create(:tracker_subscription, integration: integration, strategy: "app", status: "active")
    end
  end

  teardown do
    subscription_ids = Array(@subscriptions).map(&:id)
    TrackerDelivery.where(tracker_subscription_id: subscription_ids).delete_all
    TrackerSubscription.where(id: subscription_ids).delete_all
    Integration.where(id: Array(@integrations).map(&:id)).delete_all
    # Before the user: projects.owner_id references it. Rows are deleted directly,
    # so `dependent: :destroy` never fires and every dependent is cleared by hand.
    Array(@projects).each(&:delete)
    if @user
      @user.company_memberships.delete_all
      UserIdentity.where(user_id: @user.id).delete_all
      UserSession.where(user_id: @user.id).delete_all
      @user.delete
    end
    if @company
      CompanyAuthPolicy.where(company_id: @company.id).delete_all
      IdentityProvider.where(company_id: @company.id).delete_all
      @company.delete
    end
  end

  test "a webhook does not wait for a subscription another delivery is marking" do
    held_throughout = while_locked(@subscriptions.second, "FOR NO KEY UPDATE") { post_linear_app_webhook }

    assert held_throughout, "the request waited for the locked row"
    assert_response :ok
    assert_equal @subscriptions.map(&:id).sort, TrackerDelivery.where(tracker_subscription: @subscriptions).pluck(:tracker_subscription_id).sort
    first, second, third = @subscriptions.map { |subscription| subscription.reload.last_event_at }
    assert_not_nil first
    assert_nil second
    assert_not_nil third
  end

  test "a subscription whose delivery is being recorded is still marked heard" do
    held_throughout = while_locked(@subscriptions.second, "FOR KEY SHARE") { post_linear_app_webhook }

    assert held_throughout, "the request waited for the locked row"
    assert_response :ok
    assert @subscriptions.all? { |subscription| subscription.reload.last_event_at.present? }
  end

  private

  # Bounded: a request that waits for the lock finishes only after the holder gives up.
  def while_locked(subscription, mode)
    locked = Queue.new
    release = Queue.new
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        TrackerSubscription.transaction do
          TrackerSubscription.lock(mode).find(subscription.id)
          locked << true
          release.pop(timeout: WAIT).present?
        end
      end
    end
    assert locked.pop(timeout: WAIT), "the row was never locked"
    yield
    release << true
    holder.value
  ensure
    release&.push(true)
    holder&.join
  end

  def post_linear_app_webhook
    raw = { type: "Issue", action: "update", organizationId: FakeLinear::Api::ORGANIZATION,
            webhookTimestamp: (Time.current.to_f * 1000).to_i, createdAt: "2026-10-01T10:00:00.000Z",
            actor: { id: "u-ada", name: "Ada" },
            data: { id: FakeLinear::Api::ISSUE_1, teamId: FakeLinear::Api::ENG, stateId: "st-ready",
                    state: { name: "Ready for AI" }, updatedAt: "2026-10-01T10:00:00.000Z" },
            updatedFrom: { stateId: "st-backlog" } }.to_json
    headers = { "CONTENT_TYPE" => "application/json", "Linear-Delivery" => "ld-1",
                "Linear-Signature" => linear_signature(raw, "linear-app-webhook-secret") }

    post "/webhooks/trackers/app/linear", params: raw, headers: headers
  end
end

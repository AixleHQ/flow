# frozen_string_literal: true

require "test_helper"

class Web::NotificationsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user, name: "Web")
    @workflow = create(:workflow, scope: @project, name: "Deploy")
    @run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    sign_in_as(@user)
  end

  def failed_item(**attributes)
    create(:notification, user: @user, company: @company, project: @project, subject: @run,
                          params: { "run_id" => @run.id, "workflow_name" => "Deploy", "project_name" => "Web" },
                          **attributes)
  end

  test "the Inbox lists the person's items and every page shares the unread count" do
    item = failed_item
    create(:notification, user: create(:user, company: @company), company: @company)

    get notifications_path

    assert_inertia_page "Notifications/Index"
    props = inertia.props
    assert_equal [ item.id ], props[:notifications].pluck(:id)
    row = props[:notifications].first
    assert_equal [ { text: "Deploy", strong: true }, { text: " failed", strong: false } ],
                 row[:title].map { |segment| segment.symbolize_keys.slice(:text, :strong) }
    assert row[:unread]
    assert_equal "danger", row[:tone]
    assert_equal 1, props[:inbox][:unreadCount]
    assert props[:inbox][:stream].present?
    assert_equal false, props[:hasMore] # rubocop:disable Minitest/RefuteFalse
  end

  test "the needs-action tab shows only what still waits" do
    failed_item
    waiting = create(:notification, user: @user, company: @company, project: @project, kind: "run.paused_on_login")

    get notifications_path(tab: "needs_action")

    assert_equal [ waiting.id ], inertia.props[:notifications].pluck(:id)
    assert_equal 1, inertia.props[:counts][:needsAction]
  end

  test "opening an item reads it and goes where it points" do
    item = failed_item

    get notification_path(item)

    assert_redirected_to "/company/#{@company.slug}/projects/#{@project.id}/workflow_runs/#{@run.id}"
    assert_not item.reload.unread?
  end

  test "a release announcement lists what changed and opens the changelog at that release" do
    item = create(:notification, :release, user: @user)

    get notifications_path

    row = inertia.props[:notifications].find { |notification| notification[:id] == item.id }
    assert_equal [ "What's new in Aixle Flow ", "1.30.0" ], row[:title].pluck(:text)
    assert_nil row[:companyName]
    assert_equal({ area: "Integrations",
                   text: "Agents can read a person's own Gmail, Google Calendar and Google Meet in that person's own tasks." },
                 row[:highlights].first.symbolize_keys)

    get notification_path(item), headers: { "X-Inertia" => "true" }
    assert_response :conflict
    assert_equal "http://www.example.com/changelog#v1.30.0", response.headers["X-Inertia-Location"]
    assert_not item.reload.unread?

    get notification_path(item)
    assert_redirected_to "/changelog#v1.30.0"
  end

  test "an item can be marked unread, read and archived, and someone else's cannot be touched" do
    item = failed_item(read_at: Time.current)
    other = create(:notification, user: create(:user, company: @company), company: @company)

    patch notification_path(item), params: { state: "unread" }
    assert item.reload.unread?
    patch notification_path(item), params: { state: "archived" }
    assert item.reload.archived_at.present?

    patch notification_path(other), params: { state: "archived" }
    assert_response :not_found
    assert_nil other.reload.archived_at
  end

  test "mark all read reads every visible item" do
    items = [ failed_item, create(:notification, user: @user, company: @company) ]

    post mark_all_read_notifications_path

    assert_redirected_to notifications_path
    assert(items.none? { |item| item.reload.unread? })
  end

  test "opening a run reads what the Inbox said about it, and a live reload of an open page does not" do
    item = failed_item
    path = company_project_workflow_run_path(@project, @run, company_slug: @company.slug)

    get path, headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/WorkflowRuns/ShowPage",
                         "X-Inertia-Partial-Data" => "inbox" }
    assert item.reload.unread?

    get path
    assert_response :success
    assert_not item.reload.unread?
  end

  test "settings save one switch, reset them all and mute a project" do
    get profile_notifications_path
    assert_inertia_page "Profile/Notifications"
    assert_includes inertia.props[:settings][:categories].pluck(:key), "runs"
    assert_equal [ "release.published" ],
                 inertia.props[:settings][:categories].find { |category| category[:key] == "product" }[:rows].pluck(:key)

    patch profile_notifications_path, params: { kinds: { "run.failed.mine" => "false" } }
    assert_redirected_to profile_notifications_path
    assert_equal({ "run.failed.mine" => false }, NotificationPreference.where(user: @user).pluck(:kind, :enabled).to_h)

    post reset_profile_notifications_path
    assert_empty NotificationPreference.where(user: @user)

    post profile_notification_mutes_path, params: { project_id: @project.id }
    assert NotificationProjectMute.exists?(user: @user, project: @project)
    delete profile_notification_mute_path(@project.id)
    assert_not NotificationProjectMute.exists?(user: @user, project: @project)
  end

  test "muting a project or turning a kind off from the Inbox returns to the Inbox" do
    inbox = { "HTTP_REFERER" => notifications_url }

    post profile_notification_mutes_path, params: { project_id: @project.id }, headers: inbox
    assert_redirected_to notifications_url
    patch profile_notifications_path, params: { kinds: { "run.failed.mine" => "false" } }, headers: inbox
    assert_redirected_to notifications_url

    assert NotificationProjectMute.exists?(user: @user, project: @project)
    assert_not NotificationPreference.find_by!(user: @user, kind: "run.failed.mine").enabled
  end

  test "a project the person cannot reach cannot be muted" do
    hidden = create(:project, company: @company, owner: create(:user, company: @company))

    post profile_notification_mutes_path, params: { project_id: hidden.id }

    assert_response :not_found
    assert_not NotificationProjectMute.exists?(user: @user)
  end

  test "a whole workspace is muted and unmuted, and the daily digest turned on, from the settings" do
    other = create(:company, name: "Other")
    create(:company_membership, user: @user, company: other)

    post profile_notification_company_mutes_path, params: { company_id: other.id }
    get profile_notifications_path
    assert_equal [ "Other" ], inertia.props[:settings][:mutedCompanies].pluck(:name)

    delete profile_notification_company_mute_path(other.id)
    assert_not NotificationCompanyMute.exists?(user: @user)

    patch profile_notifications_path, params: { digest: "true" }
    assert @user.reload.inbox_digest?
  end

  test "a workspace the person is not in cannot be muted" do
    post profile_notification_company_mutes_path, params: { company_id: create(:company).id }

    assert_response :not_found
    assert_not NotificationCompanyMute.exists?(user: @user)
  end

  test "signed out, the Inbox asks for a sign-in" do
    delete logout_path

    get notifications_path

    assert_response :redirect
  end
end

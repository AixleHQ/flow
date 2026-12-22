# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::PagesControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD, name: "Dana Kim")
    @project = create(:project, company: @company, owner: @user)
    @step = create(:step, workflow: create(:workflow, scope: @project), name: "Draft plan")
    @page = create(:page, :published, project: @project, owner: @user, title: "Launch plan")
    Bullet.enable = false
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "index lists the project's pages and the steps a page agent can take its setup from" do
    get company_project_pages_path(@project)

    assert_inertia_page "Projects/Pages/PagesPage"
    assert_inertia_props do |props|
      assert_equal [ "Launch plan" ], props[:pages].pluck(:title)
      assert props[:available]
      assert_nil props[:unavailableReason]
      assert_equal [ "Draft plan" ], props[:steps].pluck(:name)
    end
    assert_not_includes response.body, @page.password
  end

  test "index says why pages are unavailable without a pages domain" do
    Settings.pages.stubs(:domain).returns("")

    get company_project_pages_path(@project)

    assert_inertia_props do |props|
      assert_equal false, props[:available] # rubocop:disable Minitest/RefuteFalse
      assert_match(/no pages domain/, props[:unavailableReason])
    end
  end

  test "show frames the latest version through a signed canvas address and never carries the password" do
    get company_project_page_path(@project, @page)

    assert_inertia_page "Projects/Pages/PageScreen"
    assert_inertia_props do |props|
      assert_equal 1, props[:canvasVersion]
      assert props[:canvasUrl].start_with?("https://#{@page.public_id}-c.pages.test/v/1/")
      assert_equal "https://#{@page.public_id}-c.pages.test", props[:canvasOrigin]
      assert_equal [ 1 ], props[:versions].pluck(:number)
      assert_equal [], props[:documents]
    end
    assert_not_includes response.body, @page.password
  end

  test "show reads what the Inbox said about the page's open review, and says visitors can have it closed" do
    review = create(:page_review, :gated, page: @page)
    item = create(:notification, user: @user, company: @company, project: @project, kind: "review.requested",
                                 subject: review, params: { "review_id" => review.id, "page_title" => "Launch plan" })
    @page.update!(setup_step: @step)

    get company_project_page_path(@project, @page)

    assert_not item.reload.unread?
    assert_inertia_props { |props| assert_includes props[:reach][:tools], "review_complete" }
  end

  test "index lists the project's reviews, which the member has reviewed and what visitors said" do
    asked = create(:page_review, page: @page)
    create(:page_review_submission, page_review: asked, reviewer_name: "Pat", verified: false, verdict: "needs_changes")
    reviewed = create(:page_review, page: create(:page, :published, project: @project), state: "completed")
    create(:page_review_submission, page_review: reviewed, user: @user, verified: true)

    get company_project_pages_path(@project)

    assert_inertia_props do |props|
      by_id = props[:reviews].index_by { |review| review[:id] }
      assert_equal [ false, 1, "needs_changes" ], by_id[asked.id].values_at(:reviewedByMe, :visitorReviews, :visitorVerdict)
      assert_equal [ true, 0, nil ], by_id[reviewed.id].values_at(:reviewedByMe, :visitorReviews, :visitorVerdict)
    end
  end

  test "show carries the page's reviews with their feedback, newest first, and the older one a link names" do
    old = create(:page_review, page: @page, state: "completed", created_at: 2.years.ago, closed_reason: "session_ended")
    10.times { |i| create(:page_review, page: @page, state: "completed", created_at: (i + 2).days.ago) }
    open = create(:page_review, :gated, page: @page, note: "Check Q3")
    create(:page_review_submission, page_review: open, reviewer_name: "Pat", verified: false)

    get company_project_page_path(@project, @page)
    assert_inertia_props do |props|
      assert_equal [ 10, open.id, "Check Q3" ], [ props[:reviews].size, props[:reviews].first[:id], props[:reviews].first[:note] ]
      assert_equal [ "Pat" ], props[:reviews].first[:submissions].pluck(:reviewerName)
      assert_nil props[:reviewWork]
    end

    get company_project_page_path(@project, @page, review: old.id)
    assert_inertia_props { |props| assert_equal [ old.id, "session_ended" ], props[:reviews].last.values_at(:id, :closedReason) }
  end

  test "show says what works on the feedback of a closed review until a newer version is out" do
    column = create(:board_column, board: create(:board, project: @project), name: "In Progress")
    task = create(:board_task, board_column: column)
    create(:page_review, :gated, page: @page, board_task: task, state: "completed", verdict: "changes_requested", closed_at: 1.minute.from_now)
    run = create(:workflow_run, :running, workflow: create(:workflow, scope: @project), project: @project, user: @user, board_task: task)

    get company_project_page_path(@project, @page)
    assert_inertia_props do |props|
      assert_equal({ runId: run.id, sessionId: nil, taskColumn: "In Progress" }, props[:reviewWork].to_h.symbolize_keys)
    end

    create(:page_version, page: @page, number: 2, created_at: 2.minutes.from_now)
    @page.update!(latest_version: 2)
    get company_project_page_path(@project, @page)
    assert_inertia_props { |props| assert_nil props[:reviewWork] }
  end

  test "a page of another project is not found" do
    get company_project_page_path(@project, create(:page, :published))

    assert_response :not_found
  end

  test "create makes a page owned by the member, with chat on with or without a step" do
    post company_project_pages_path(@project), params: { title: " Pricing ", brief: "For sales" }

    page = Page.find_by!(title: "Pricing")
    assert_redirected_to company_project_page_path(@project, page)
    assert_equal [ @user, @user, false ], [ page.owner, page.created_by, page.chat_enabled? ]

    post company_project_pages_path(@project), params: { title: "Ask us", chat_enabled: "1" }

    ask = Page.find_by!(title: "Ask us")
    assert_equal [ true, "person", nil ], [ ask.chat_enabled?, ask.chat_enabled_via, ask.setup_step ]

    post company_project_pages_path(@project), params: { title: "Quote", setup_step_id: @step.id, chat_enabled: "1" }

    quote = Page.find_by!(title: "Quote")
    assert_equal [ true, "person", @step ], [ quote.chat_enabled?, quote.chat_enabled_via, quote.setup_step ]
  end

  test "create is refused without a pages domain" do
    Settings.pages.stubs(:domain).returns("")

    assert_no_difference -> { Page.count } do
      post company_project_pages_path(@project), params: { title: "Pricing" }
    end
    assert_redirected_to company_project_pages_path(@project)
    assert_match(/no pages domain/, flash[:alert])
  end

  test "update changes the settings, and turning a page off stops its agent" do
    session = create(:terminal_session, :agent_session, :running, user: @user, project: @project, mode: "interactive")
    @page.update!(chat_enabled: true, current_session: session)

    patch company_project_page_path(@project, @page),
          params: { title: "Launch plan v2", suspend_after_minutes: "60", state: "off" }

    @page.reload
    assert_equal [ "Launch plan v2", 60, "off" ], [ @page.title, @page.suspend_after_minutes, @page.state ]
    assert_nil @page.current_session
    assert_equal "finished", session.reload.state
  end

  test "update shares the page with the company and takes it back" do
    patch company_project_page_path(@project, @page), params: { shared_with_company: "true" }
    assert @page.reload.shared_with_company?

    patch company_project_page_path(@project, @page), params: { shared_with_company: "false" }
    assert_equal false, @page.reload.shared_with_company? # rubocop:disable Minitest/RefuteFalse
  end

  test "update turning a page back on forgets its agent's failures, and refuses invalid values" do
    @page.update!(state: "paused", session_failures: 2)

    patch company_project_page_path(@project, @page), params: { state: "enabled" }
    assert_equal [ "enabled", 0 ], [ @page.reload.state, @page.session_failures ]

    patch company_project_page_path(@project, @page), params: { suspend_after_minutes: "5" }
    assert_match(/Suspend after/, flash[:alert])
    assert_nil @page.reload.suspend_after_minutes
  end

  test "the password is shown, regenerated and set only as JSON" do
    post password_company_project_page_path(@project, @page)
    assert_response :success
    assert_equal [ @page.password, @page.link_with_password, 1 ], response.parsed_body.values_at("password", "link", "password_version")

    old = @page.password
    post password_company_project_page_path(@project, @page), params: { op: "regenerate" }
    assert_not_equal old, response.parsed_body["password"]
    assert_equal 2, @page.reload.password_version

    post password_company_project_page_path(@project, @page), params: { op: "set", password: "short" }
    assert_response :unprocessable_content
    assert_equal "At least 12 characters", response.parsed_body["message"]

    post password_company_project_page_path(@project, @page), params: { op: "set", password: "a-long-shared-secret" }
    assert @page.reload.password_matches?("a-long-shared-secret")
  end

  test "a page set to open in Flow only gives its password to nobody, and still opens here" do
    patch company_project_page_path(@project, @page), params: { password_access: "false" }
    assert_not @page.reload.password_access?

    post password_company_project_page_path(@project, @page)
    assert_response :conflict
    assert_not_includes response.body, @page.password

    get company_project_page_path(@project, @page)
    assert_response :success
  end

  test "the App tab gets an entry link to the live app only while the page agent serves one" do
    post app_company_project_page_path(@project, @page)
    assert_response :not_found

    session = create(:terminal_session, :agent_session, :running, state: "ready", user: @user, project: @project)
    @page.update!(chat_enabled: true, setup_step: @step, current_session: session, app_open: true)
    post app_company_project_page_path(@project, @page)

    assert_response :success
    assert_match %r{\Ahttps://#{@page.public_id}-app\.pages\.test/_flow/enter/\d+\.[\w-]+\z}, response.parsed_body["url"]
  end

  test "Start starts a page agent that never ran" do
    mock_temporal_start
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @page.update!(chat_enabled: true, setup_step: @step)

    post wake_company_project_page_path(@project, @page)

    assert_equal "Starting the page agent", flash[:notice]
    assert @page.reload.current_session.page_agent?
  end

  test "chat is turned on with a step, as the member, and off again with its agent stopped" do
    post chat_company_project_page_path(@project, @page), params: { enabled: "true", setup_step_id: @step.id }

    @page.reload
    assert_equal [ true, "person", @step, @user ], [ @page.chat_enabled?, @page.chat_enabled_via, @page.setup_step, @page.owner ]

    post chat_company_project_page_path(@project, @page), params: { enabled: "false" }
    assert_not @page.reload.chat_enabled?
    assert_equal "Chat is off", flash[:notice]
  end

  test "chat turns on without a step, keeps the page's step when none is passed, and drops it when cleared" do
    post chat_company_project_page_path(@project, @page), params: { enabled: "true" }
    assert_equal "Chat is on", flash[:notice]
    assert_equal [ true, nil ], [ @page.reload.chat_enabled?, @page.setup_step ]

    @page.update!(setup_step: @step, chat_enabled: false)
    post chat_company_project_page_path(@project, @page), params: { enabled: "true" }
    assert_equal @step, @page.reload.setup_step

    post chat_company_project_page_path(@project, @page), as: :json, params: { enabled: true, setup_step_id: nil }
    assert_equal [ true, nil ], [ @page.reload.chat_enabled?, @page.setup_step ]
  end

  test "settings list only the page's own tools as what visitors reach on a page with no step" do
    @page.update!(chat_enabled: true)

    get company_project_page_path(@project, @page)

    assert_inertia_props do |props|
      reach = props[:reach]
      assert_equal [ "review_complete" ], reach[:tools]
      assert_equal [ [], [], [], [], [] ], reach.values_at(:skills, :mcpServers, :repositories, :configItems, :assets)
      assert_equal [ "Launch plan" ], reach[:pages]
    end
  end

  test "a member's message is queued for the page agent and delivery starts" do
    @page.update!(chat_enabled: true, setup_step: @step)

    assert_enqueued_with(job: Pages::DeliveryJob, args: [ "messages", @page.id, 0 ]) do
      post messages_company_project_page_path(@project, @page), params: { text: " Add Q3 ", canvas_version: "1" }
    end

    message = @page.messages.last
    assert_equal [ "member", "Dana Kim", @user, "Add Q3", "flow", "queued", 1 ],
                 [ message.role, message.author_name, message.user, message.body, message.via, message.state, message.canvas_version ]
  end

  test "comments sent with a message become a list in its body, after the member's words" do
    @page.update!(chat_enabled: true, setup_step: @step)

    post messages_company_project_page_path(@project, @page), as: :json, params: {
      text: "Tighter, please", canvas_version: 1,
      notes: [ { label: "change", text: "Bigger", anchor: { selector: "#price", flow_id: "price", quote: "$49" } },
               { label: "remove", text: "", anchor: { flow_id: "faq" } } ]
    }

    assert_equal <<~BODY.chomp, @page.messages.last.body
      Tighter, please

      Comments on the canvas:
      - ✏️ Change this on “$49” (price): Bigger
      - 🗑 Remove (faq)
    BODY
  end

  test "a message keeps its comments, and goes under the message it answers" do
    asked = create(:page_message, page: @page)
    @page.update!(chat_enabled: true, message_seq: asked.n)

    post messages_company_project_page_path(@project, @page), params: {
      text: "Here", notes: [ { label: "question", text: "Why?", anchor: { flowId: "price" } } ], reply_to: asked.n
    }

    message = @page.messages.last
    assert_equal [ "Here", asked.n ], [ message.text, message.reply_to_n ]
    assert_equal [ { "label" => "question", "text" => "Why?", "anchor" => { "flow_id" => "price" } } ], message.notes
  end

  test "comments alone make a message; a comment that is not one, or too many, are refused" do
    @page.update!(chat_enabled: true, setup_step: @step)
    path = messages_company_project_page_path(@project, @page)

    post path, as: :json, params: { notes: [ { label: "like", anchor: { flow_id: "hero" } } ] }
    assert_equal "Comments on the canvas:\n- 👍 Keep this (hero)", @page.messages.last.body

    post path, as: :json, params: { text: "Hi", notes: [ { label: "change", text: " ", anchor: { flow_id: "hero" } } ] }
    assert_equal "A comment was not understood", flash[:alert]
    post path, as: :json, params: { notes: Array.new(Pages::Comments::MAX + 1) { { label: "like", anchor: { flow_id: "x" } } } }
    assert_equal "Send at most #{Pages::Comments::MAX} comments at once", flash[:alert]
    assert_equal 1, @page.messages.count
  end

  test "a message from the canvas's own controls is marked as sent from the canvas" do
    @page.update!(chat_enabled: true, setup_step: @step)

    post messages_company_project_page_path(@project, @page), params: { text: "Chose: Option B", via: "canvas" }
    post messages_company_project_page_path(@project, @page), params: { text: "Hello", via: "page" }

    assert_equal [ "canvas", "flow" ], @page.messages.order(:n).pluck(:via)
  end

  test "clearing the setup step keeps the chat on, for an agent with no step from its next start" do
    session = create(:terminal_session, :agent_session, :running, user: @user, project: @project, mode: "interactive")
    @page.update!(chat_enabled: true, setup_step: @step, current_session: session)

    patch company_project_page_path(@project, @page), params: { setup_step_id: "" }

    @page.reload
    assert_nil @page.setup_step
    assert @page.chat_enabled?
    assert_equal "running", session.reload.state
  end

  test "turning a paused page back on clears its reason and delivers the messages that waited" do
    @page.update!(chat_enabled: true, state: "paused", paused_reason: "Connect Codex", session_failures: 2)
    create(:page_message, page: @page, state: "queued")

    assert_enqueued_with(job: Pages::DeliveryJob, args: [ "messages", @page.id, 0 ]) do
      patch company_project_page_path(@project, @page), params: { state: "enabled" }
    end

    @page.reload
    assert_equal [ "enabled", nil, 0 ], [ @page.state, @page.paused_reason, @page.session_failures ]
  end

  test "the page's screen says why it is paused" do
    @page.update!(state: "paused", paused_reason: "Connect Codex")

    get company_project_page_path(@project, @page)

    assert_inertia_props { |props| assert_equal "Connect Codex", props[:page][:pausedReason] }
  end

  test "project pages share whether pages are on and the open reviews, for the sidebar" do
    create(:page_review, page: @page, project: @project)

    get company_project_pages_path(@project)

    assert_inertia_props do |props|
      assert_equal({ available: true, openReviews: 1 }, props[:projectPages].to_h.symbolize_keys)
    end
  end

  test "a message is refused while chat is off or when it is empty" do
    post messages_company_project_page_path(@project, @page), params: { text: "Hello" }
    assert_equal "Chat is off on this page", flash[:alert]

    @page.update!(chat_enabled: true, setup_step: @step)
    post messages_company_project_page_path(@project, @page), params: { text: "  " }
    assert_equal "Write a message", flash[:alert]
    assert_empty @page.messages
  end

  test "the expiry is set at creation and changed later, never into the past" do
    travel_to Time.utc(2026, 3, 10, 12) do
      post company_project_pages_path(@project), params: { title: "Client portal", expires_at: "never" }
      page = Page.find_by!(title: "Client portal")
      assert_nil page.expires_at

      get company_project_pages_path(@project)
      assert_inertia_props { |props| assert_equal Settings.pages.expiry_days.to_i, props[:expiryDays] }

      patch company_project_page_path(@project, page), params: { expires_at: "2026-09-01T15:59:59Z" }
      assert_equal Time.utc(2026, 9, 1, 15, 59, 59), page.reload.expires_at
      patch company_project_page_path(@project, page), params: { title: "Portal" }
      assert_equal Time.utc(2026, 9, 1, 15, 59, 59), page.reload.expires_at

      patch company_project_page_path(@project, page), params: { expires_at: "2026-03-01" }
      assert_match(/must be in the future/, flash[:alert])
      assert_equal Time.utc(2026, 9, 1, 15, 59, 59), page.reload.expires_at

      assert_no_difference -> { Page.count } do
        post company_project_pages_path(@project), params: { title: "Late", expires_at: "2026-03-01" }
      end
      assert_match(/must be in the future/, flash[:alert])
    end
  end

  test "a later expiry serves an expired page again" do
    @page.update!(expires_at: 1.day.ago)

    patch company_project_page_path(@project, @page), params: { expires_at: 5.days.from_now.iso8601 }

    assert @page.reload.live?
  end

  test "reset and disable" do
    post reset_company_project_page_path(@project, @page)
    assert_equal 2, @page.reload.conversation_number

    delete company_project_page_path(@project, @page)
    assert_redirected_to company_project_pages_path(@project)
    assert @page.reload.off?
  end
end

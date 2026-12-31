# frozen_string_literal: true

require "test_helper"

# The calls the `pages` service makes (docs/design/interactive-pages.md §6.2), authenticated
# by PAGES_INTERNAL_TOKEN.
class Api::V1::Internal::PagesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    company = create(:company)
    @owner = create(:user, company: company)
    @project = create(:project, company: company, owner: @owner)
    @step = create(:step, workflow: create(:workflow, scope: @project))
    @page = create(:page, :published, project: @project, owner: @owner, title: "Launch plan")
  end

  def auth(token = Settings.pages.internal_token)
    { "Authorization" => "Bearer #{token}" }
  end

  def chat_on!
    @page.update!(chat_enabled: true, setup_step: @step)
  end

  test "every call needs the internal token, and an installation without one refuses them all" do
    get api_v1_internal_page_path(@page.public_id)
    assert_response :unauthorized

    get api_v1_internal_page_path(@page.public_id), headers: auth("not-the-token")
    assert_response :unauthorized

    Settings.pages.stubs(:internal_token).returns("")
    get api_v1_internal_page_path(@page.public_id), headers: auth("")
    assert_response :unauthorized
  end

  test "show gives the page's state and nothing secret; an unknown page is not found, one not served is gone" do
    get api_v1_internal_page_path(@page.public_id.upcase), headers: auth

    assert_response :success
    body = response.parsed_body
    assert_equal [ @page.public_id, "Launch plan", "enabled", 1, false, [ 1 ] ],
                 [ body["public_id"], body["title"], body["state"], body["latest_version"], body["chat"],
                   body["versions"].pluck("number") ]
    assert_not_includes response.body, @page.password

    get api_v1_internal_page_path("nosuchpage00"), headers: auth
    assert_response :not_found

    @page.update!(taken_down_at: Time.current)
    get api_v1_internal_page_path(@page.public_id), headers: auth
    assert_response :gone
  end

  test "show names the documents of each version that has some, for the page's own viewer" do
    @page.versions.first.update!(manifest: [ { "path" => "index.html" }, { "path" => "documents/report.docx" },
                                             { "path" => "documents/notes.txt" }, { "path" => "report.pdf" } ])

    get api_v1_internal_page_path(@page.public_id), headers: auth

    assert_equal [ "documents/report.docx" ], response.parsed_body["versions"].first["documents"]
  end

  test "the open review tells the page whether a verdict on it closes it outright" do
    review = create(:page_review, page: @page, note: "Check Q3")

    get api_v1_internal_page_path(@page.public_id), headers: auth

    assert_equal({ "id" => review.id, "note" => "Check Q3", "page_version" => 1, "mode" => "interactive" },
                 response.parsed_body["review"])
  end

  test "a page is gone once the installation has no pages domain" do
    Settings.pages.stubs(:domain).returns("")

    get api_v1_internal_page_path(@page.public_id), headers: auth

    assert_response :gone
  end

  test "unlock checks the password and refuses an address after ten failures" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)

    post unlock_api_v1_internal_page_path(@page.public_id), params: { password: @page.password, ip: "203.0.113.7" }, headers: auth
    assert_response :success
    assert_equal 1, response.parsed_body["password_version"]

    Pages::UnlockThrottle::PER_ADDRESS.times do
      post unlock_api_v1_internal_page_path(@page.public_id), params: { password: "guess", ip: "203.0.113.7" }, headers: auth
      assert_response :unauthorized
    end
    post unlock_api_v1_internal_page_path(@page.public_id), params: { password: @page.password, ip: "203.0.113.7" }, headers: auth
    assert_response :too_many_requests

    post unlock_api_v1_internal_page_path(@page.public_id), params: { password: @page.password, ip: "198.51.100.2" }, headers: auth
    assert_response :success
  end

  test "a page that takes no password unlocks for nobody and says where it opens in Flow, naming no company" do
    get api_v1_internal_page_path(@page.public_id), headers: auth
    assert_nil response.parsed_body["flow_url"]

    @page.update!(password_access: false)
    post unlock_api_v1_internal_page_path(@page.public_id), params: { password: @page.password, ip: "203.0.113.7" }, headers: auth
    assert_response :forbidden

    get api_v1_internal_page_path(@page.public_id), headers: auth
    assert_equal "/pages/#{@page.public_id}", URI(response.parsed_body["flow_url"]).path
    assert_not_includes response.body, @project.company.slug
  end

  test "a visitor's message is queued for the page agent as unverified, and delivery starts" do
    chat_on!

    assert_enqueued_with(job: Pages::DeliveryJob, args: [ "messages", @page.id, 0 ]) do
      post messages_api_v1_internal_page_path(@page.public_id),
           params: { text: " Add Q3 ", name: "Pat", via: "canvas", canvas_version: "1" }, headers: auth
    end

    assert_response :accepted
    message = @page.messages.last
    assert_equal [ "visitor", "Pat", nil, "Add Q3", "canvas", "queued", 1, message.n ],
                 [ message.role, message.author_name, message.user, message.body, message.via, message.state,
                   message.canvas_version, response.parsed_body["n"] ]

    get messages_api_v1_internal_page_path(@page.public_id), params: { after: 0 }, headers: auth
    assert_equal [ [ "Pat", false, "Add Q3" ] ], response.parsed_body["messages"].map { |m| m.values_at("author", "verified", "body") }
    get messages_api_v1_internal_page_path(@page.public_id), params: { after: message.n }, headers: auth
    assert_empty response.parsed_body["messages"]
  end

  test "a visitor's comments come in their message's body; one that is not a comment is refused" do
    chat_on!

    post messages_api_v1_internal_page_path(@page.public_id), as: :json, headers: auth,
         params: { name: "Pat", notes: [ { label: "question", text: "Why $49?", anchor: { quote: "$49" } } ] }

    assert_response :accepted
    message = @page.messages.last
    assert_equal "Comments on the canvas:\n- ❓ Explain on “$49”: Why $49?", message.body
    post messages_api_v1_internal_page_path(@page.public_id), as: :json, headers: auth, params: { text: "And the VAT?", reply_to: message.n }
    get messages_api_v1_internal_page_path(@page.public_id), params: { after: 0 }, headers: auth
    asked, followed = response.parsed_body["messages"]
    assert_equal [ "", "question", nil ], [ asked["text"].to_s, asked["notes"].sole["label"], asked["reply_to"] ]
    assert_equal [ [], message.n ], followed.values_at("notes", "reply_to")

    post messages_api_v1_internal_page_path(@page.public_id), as: :json, headers: auth,
         params: { notes: [ { label: "change", anchor: { flow_id: "hero" } } ] }
    assert_response :unprocessable_content
    assert_equal 2, @page.messages.count
  end

  test "a message is refused while chat is off, when empty, too large or past the queue's limit" do
    post messages_api_v1_internal_page_path(@page.public_id), params: { text: "Hi" }, headers: auth
    assert_response :conflict

    chat_on!
    post messages_api_v1_internal_page_path(@page.public_id), params: { text: " " }, headers: auth
    assert_response :unprocessable_content
    post messages_api_v1_internal_page_path(@page.public_id), params: { text: "a" * (PageMessage::MAX_BYTES + 1) }, headers: auth
    assert_response :content_too_large

    PageMessage::QUEUE_LIMIT.times { |i| create(:page_message, page: @page, n: 1_000 + i) }
    post messages_api_v1_internal_page_path(@page.public_id), params: { text: "One more" }, headers: auth
    assert_response :too_many_requests
    assert_equal PageMessage::QUEUE_LIMIT, @page.messages.count
  end

  test "wake is refused while chat is off" do
    post wake_api_v1_internal_page_path(@page.public_id), headers: auth

    assert_response :conflict
  end

  test "a visitor's review goes on the open review, unverified" do
    review = create(:page_review, page: @page)

    post reviews_api_v1_internal_page_path(@page.public_id), headers: auth, params: {
      review_id: review.id, name: "Pat", verdict: "looks_good", note: "Nice", page_version: 1,
      notes: [ { label: "like", anchor: { selector: "h1" } } ]
    }

    assert_response :created
    submission = review.submissions.last
    assert_equal [ "Pat", false, "looks_good", "page", 1 ],
                 [ submission.reviewer_name, submission.verified?, submission.verdict, submission.via.to_s,
                   submission.page_version ]
    assert_equal [ { "label" => "like", "text" => "", "anchor" => { "selector" => "h1" } } ], submission.notes
  end

  test "a visitor's verdict on an older version closes nothing until they confirm it" do
    review = create(:page_review, page: @page)
    create(:page_version, page: @page, number: 2)
    @page.update!(latest_version: 2)
    verdict = { review_id: review.id, name: "Pat", verdict: "looks_good", page_version: 1 }

    post reviews_api_v1_internal_page_path(@page.public_id), headers: auth, params: verdict
    assert_response :precondition_failed
    assert review.reload.open?
    assert_empty review.submissions

    post reviews_api_v1_internal_page_path(@page.public_id), headers: auth, params: { **verdict, confirm_older_version: true }
    assert_response :created
    assert_equal [ "completed", 1 ], [ review.reload.state, review.submissions.last.page_version ]
  end

  test "visitors' feedback on one review stops at a hundred, whatever members have given" do
    review = create(:page_review, page: @page)
    limit = Api::V1::Internal::PagesController::VISITOR_SUBMISSIONS_PER_REVIEW
    create(:page_review_submission, page_review: review, user: create(:user), verified: true)
    create_list(:page_review_submission, limit - 1, page_review: review)

    2.times { post reviews_api_v1_internal_page_path(@page.public_id), params: { review_id: review.id, name: "Pat" }, headers: auth }

    assert_response :too_many_requests
    assert_equal limit, review.submissions.where(verified: false).count
  end

  test "a review for a review that is not the open one, or with invalid notes, is refused" do
    review = create(:page_review, page: @page)

    post reviews_api_v1_internal_page_path(@page.public_id), params: { review_id: review.id + 1, name: "Pat" }, headers: auth
    assert_response :conflict

    post reviews_api_v1_internal_page_path(@page.public_id), headers: auth,
                                                             params: { review_id: review.id, notes: [ { label: "change" } ] }
    assert_response :unprocessable_content
    assert_empty review.submissions
  end

  test "the app target exists only for a page whose agent opened the App tab, while that agent runs" do
    get app_target_api_v1_internal_page_path(@page.public_id), headers: auth
    assert_response :not_found

    chat_on!
    @page.update!(app_open: true)
    get app_target_api_v1_internal_page_path(@page.public_id), headers: auth
    assert_response :conflict
  end
end

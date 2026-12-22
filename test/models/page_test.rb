# frozen_string_literal: true

require "test_helper"

class PageTest < ActiveSupport::TestCase
  setup do
    @page = create(:page)
  end

  test "a new page gets a public id, a long random password and an expiry from the settings" do
    freeze_time do
      page = create(:page)

      assert_match Page::PUBLIC_ID_FORMAT, page.public_id
      assert_equal Page::PASSWORD_LENGTH, page.password.length
      assert_not_includes page.encrypted_password, page.password
      assert_equal Settings.pages.expiry_days.to_i.days.from_now, page.expires_at
      assert_equal 1, page.password_version
    end
  end

  test "the address is on the pages domain, and the access link carries the password in its fragment" do
    assert_equal "https://#{@page.public_id}.pages.test/", @page.url
    assert_equal "#{@page.url}#key=#{@page.password}", @page.link_with_password
  end

  test "a new password replaces the old one and bumps the version every access cookie carries" do
    old = @page.password

    @page.update!(password: "a-brand-new-password")

    assert @page.password_matches?("a-brand-new-password")
    assert_not @page.password_matches?(old)
    assert_equal 2, @page.password_version
    @page.regenerate_password!
    assert_equal 3, @page.reload.password_version
    assert_not @page.password_matches?("a-brand-new-password")
  end

  test "a blank candidate never matches" do
    assert_not @page.password_matches?("")
    assert_not @page.password_matches?(nil)
  end

  test "a page without an expiry never expires" do
    page = create(:page, expires_at: nil)

    assert_nil page.reload.expires_at
    assert page.live?
    assert_not page.expired?(100.years.from_now)
    assert_includes Page.live, page
  end

  test "closing password access ends the password for good, turned back on or not" do
    old = @page.password
    version = @page.password_version

    @page.update!(password_access: false)
    assert_equal version + 1, @page.password_version
    assert_not @page.password_matches?(@page.password)

    @page.update!(password_access: true)
    assert_not @page.password_matches?(old)
    assert @page.password_matches?(@page.password)
  end

  test "live means served in full; a paused page stays served, an off, taken down or expired one is neither" do
    paused = create(:page, :paused)
    off = create(:page, :off)
    taken_down = create(:page, :taken_down)
    expired = create(:page, :expired)

    assert @page.live?
    assert @page.served?
    assert_not paused.live?
    assert paused.served?
    [ off, taken_down, expired ].each do |page|
      assert_not page.live?, page.title
      assert_not page.served?, page.title
    end
    assert_equal [ @page.id ], Page.live.where(id: [ @page, paused, off, taken_down, expired ].map(&:id)).pluck(:id)
  end

  test "a page expires when its deadline passes" do
    travel_to @page.expires_at + 1.second do
      assert @page.expired?
      assert_not Page.live.exists?(@page.id)
    end
    assert_not @page.expired?
  end

  test "the setup step must be a step of a live workflow of the same project" do
    own = create(:step, workflow: create(:workflow, scope: @page.project))
    foreign = create(:step, workflow: create(:workflow, scope: create(:project, :standalone)))
    draft = create(:step, workflow: create(:workflow, scope: @page.project, draft_of: own.workflow))

    @page.setup_step = own
    assert @page.valid?, @page.errors.full_messages.to_sentence
    [ foreign, draft ].each do |step|
      @page.setup_step = step
      assert_not @page.valid?
      assert_includes @page.errors[:setup_step], "must be a step of this project"
    end
  end

  test "suspend-after is bounded" do
    @page.suspend_after_minutes = 5
    assert_not @page.valid?
    assert @page.errors.key?(:suspend_after_minutes)

    @page.suspend_after_minutes = 60
    assert @page.valid?, @page.errors.full_messages.to_sentence
  end

  test "the agent is working while something delivered after its last reply is unanswered, for at most the reply timeout" do
    freeze_time do
      create(:page_message, :agent, page: @page, created_at: 10.minutes.ago)
      assert_not @page.agent_working?

      create(:page_message, :delivered, page: @page, delivered_at: 5.minutes.ago)
      assert @page.agent_working?

      create(:page_message, :agent, page: @page, created_at: 1.minute.ago)
      assert_not @page.agent_working?

      create(:page_message, :delivered, page: @page, delivered_at: Time.current)
      assert_not @page.agent_working?(now: Page::REPLY_TIMEOUT.from_now + 1.second)
    end
  end

  test "the chat status follows the page and its agent's session" do
    owner = @page.project.owner
    assert_equal "none", @page.chat_status

    @page.update!(chat_enabled: true)
    assert_equal "none", @page.chat_status
    create(:page_message, page: @page)
    assert_equal "starting", @page.chat_status

    session = create(:terminal_session, :agent_session, :running, user: owner, project: @page.project)
    @page.update!(current_session: session)
    assert_equal "starting", @page.chat_status

    put_session_in_state!(session, :ready)
    assert_equal "ready", @page.reload.chat_status
    @page.messages.update_all(state: "delivered", delivered_at: Time.current)
    assert_equal "working", @page.chat_status

    put_session_in_state!(session, :suspended)
    assert_equal "suspended", @page.reload.chat_status

    @page.update!(state: "paused")
    assert_equal "paused", @page.chat_status
  end

  test "a session continuing a suspended one reads as waking until it is ready" do
    owner = @page.project.owner
    suspended = create(:terminal_session, :agent_session, user: owner, project: @page.project, state: "suspended")
    waking = create(:terminal_session, :agent_session, :running, user: owner, project: @page.project,
                                                                 restored_from_session: suspended)
    @page.update!(chat_enabled: true, current_session: waking)

    assert_equal "waking", @page.chat_status
  end

  test "message numbers come from the page, one after another" do
    assert_equal [ 1, 2 ], [ @page.next_message_number!, @page.next_message_number! ]
    assert_equal 2, @page.reload.message_seq
  end

  test "waiting counts queued messages" do
    create_list(:page_message, 2, page: @page)
    create(:page_message, :delivered, page: @page)

    assert_equal 2, @page.waiting_count
  end

  test "the open review is the one not yet completed" do
    create(:page_review, page: @page, state: "completed")
    open = create(:page_review, page: @page)

    assert_equal open, @page.open_review
  end
end

# frozen_string_literal: true

require "test_helper"

class PageMessageTest < ActiveSupport::TestCase
  setup do
    @page = create(:page)
  end

  test "a visitor's or a member's message is at most 8 KB" do
    %w[visitor member].each do |role|
      message = build(:page_message, page: @page, role: role, body: "a" * PageMessage::MAX_BYTES)
      assert message.valid?, message.errors.full_messages.to_sentence

      message.body = "a" * (PageMessage::MAX_BYTES + 1)
      assert_not message.valid?
      assert_includes message.errors[:body], "is too long (at most 8 KB)"
    end
  end

  test "the agent's reply may be up to 32 KB, counted in bytes" do
    reply = build(:page_message, :agent, page: @page, body: "a" * PageMessage::REPLY_MAX_BYTES)
    assert reply.valid?, reply.errors.full_messages.to_sentence

    reply.body = "é" * ((PageMessage::REPLY_MAX_BYTES / 2) + 1)
    assert_not reply.valid?
    assert_includes reply.errors[:body], "is too long (at most 32 KB)"
  end

  test "a message is verified only when a signed-in user wrote it" do
    assert_not build(:page_message, page: @page).verified?
    assert build(:page_message, page: @page, role: "member", user: @page.project.owner).verified?
  end

  test "the current conversation leaves earlier ones out" do
    old = create(:page_message, page: @page, conversation: 1)
    @page.update!(conversation_number: 2)
    current = create(:page_message, page: @page, conversation: 2)

    assert_equal [ current.id ], PageMessage.current_conversation(@page).pluck(:id)
    assert_not_includes PageMessage.current_conversation(@page), old
  end
end

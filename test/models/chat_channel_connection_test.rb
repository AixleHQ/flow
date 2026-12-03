# frozen_string_literal: true

require "test_helper"

# A channel connection binds a chat channel to one project or to the whole
# company (docs/design/shared-chat-workspaces.md §6.4, decisions 15 & 25
# superseded 2026-12-03).
class ChatChannelConnectionTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @alpha = create(:project, owner: @user, company: @company, name: "Alpha")
    @beta = create(:project, owner: @user, company: @company, name: "Beta")
    @integration = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Slack",
                                       status: :active, settings: { "team_id" => "T1" })
    @conversation = ChatConversation.create!(provider: "slack", kind: "channel", external_id: "C1",
                                             integration: @integration)
  end

  def connection(**attrs)
    ChatChannelConnection.new(chat_conversation: @conversation, company: @company, **attrs)
  end

  test "one channel can be connected to several projects of a company" do
    assert connection(project: @alpha).save
    beta = connection(project: @beta)

    assert beta.valid?, beta.errors.full_messages.to_sentence
    assert beta.save
  end

  test "the same project cannot connect one channel twice" do
    connection(project: @alpha).save!
    duplicate = connection(project: @alpha)

    assert_not duplicate.valid?
    assert_includes duplicate.errors.full_messages.join, "already"
  end

  test "two company-wide connections to one channel in a company collide" do
    connection(project: nil).save!

    assert_not connection(project: nil).valid?
  end

  test "a project connection is refused once the channel is company-wide, and the reverse" do
    connection(project: nil).save!
    scoped = connection(project: @alpha)
    assert_not scoped.valid?
    assert_includes scoped.errors.full_messages.join, "whole company"

    ChatChannelConnection.delete_all
    connection(project: @alpha).save!
    wide = connection(project: nil)
    assert_not wide.valid?
    assert_includes wide.errors.full_messages.join, "for a project"
  end

  test "the project must belong to the connection's company" do
    other_owner = create(:user, :with_company)
    other = create(:project, owner: other_owner, company: other_owner.companies.first)

    assert_not connection(project: other).valid?
  end

  test "serving_project returns the project's own connections and the company-wide ones" do
    company_wide = connection(project: nil).tap(&:save!)
    alpha = ChatChannelConnection.create!(chat_conversation: another_conversation, company: @company, project: @alpha)
    ChatChannelConnection.create!(chat_conversation: yet_another_conversation, company: @company, project: @beta)

    served = ChatChannelConnection.serving_project(@alpha)

    assert_equal [ alpha.id, company_wide.id ].sort, served.pluck(:id).sort
  end

  def another_conversation
    ChatConversation.create!(provider: "slack", kind: "channel", external_id: "C2", integration: @integration)
  end

  def yet_another_conversation
    ChatConversation.create!(provider: "slack", kind: "channel", external_id: "C3", integration: @integration)
  end
end

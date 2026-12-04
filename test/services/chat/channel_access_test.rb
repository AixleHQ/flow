# frozen_string_literal: true

require "test_helper"

# Which channels a project may use: the ones bound to it plus the company-wide
# ones (docs/design/shared-chat-workspaces.md §11.1).
class Chat::ChannelAccessTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @alpha = create(:project, owner: @user, company: @company, name: "Alpha")
    @beta = create(:project, owner: @user, company: @company, name: "Beta")
    @install = Integration.create!(provider: :slack, company: @company, connected_by: @user, name: "Slack",
                                   status: :active, settings: { "team_id" => "T1" })
  end

  def connect(external_id, name, project: nil)
    connect_chat_channel(company: @company, integration: @install, external_id: external_id, name: name, project: project)
  end

  test "a project sees the company-wide channels and its own, not another project's" do
    wide = connect("CWIDE", "general")
    alpha = connect("CALPHA", "alpha", project: @alpha)
    connect("CBETA", "beta", project: @beta)

    assert_equal [ alpha.id, wide.id ].sort, Chat::ChannelAccess.channels(@alpha).pluck(:id).sort
    assert_not_includes Chat::ChannelAccess.channels(@alpha).pluck(:name), "beta"
  end

  test "find resolves a company-wide channel for any project and a scoped one only for its project" do
    connect("CWIDE", "general")
    connect("CALPHA", "alpha", project: @alpha)

    assert Chat::ChannelAccess.find(@alpha, "slack", "alpha")
    assert Chat::ChannelAccess.find(@beta, "slack", "general")
    assert_nil Chat::ChannelAccess.find(@beta, "slack", "alpha")
  end
end

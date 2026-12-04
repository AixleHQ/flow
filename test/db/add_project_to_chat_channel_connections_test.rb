# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261203165040_add_project_to_chat_channel_connections")

# The backfill narrows a legacy project install's channels — recorded
# company-wide before project_id existed (decision 25) — to that install's
# project, and leaves every other connection company-wide.
class AddProjectToChatChannelConnectionsTest < ActiveSupport::TestCase
  setup do
    stub_slack_client!
    @owner = create(:user, :with_company)
    @company = @owner.companies.first
    @alpha = create(:project, owner: @owner, company: @company, name: "alpha")
  end

  def install(project, team_id)
    fake_slack.team_id = team_id
    Slack::IntegrationService.new(company: @company, connected_by: @owner, project: project, company_wide: project.nil?)
                             .create_from_oauth(code: SecureRandom.hex)
  end

  # The legacy shape: a channel of a project install, recorded company-wide.
  def legacy_connection(install, external_id)
    conv = connect_chat_channel(company: @company, integration: install, external_id: external_id, name: external_id.downcase)
    ChatChannelConnection.find_by!(chat_conversation: conv, company: @company).tap { |c| c.update_columns(project_id: nil) }
  end

  def backfill
    migration = AddProjectToChatChannelConnections.new
    migration.suppress_messages { migration.backfill_legacy_project_installs }
  end

  test "a legacy connection of a company's sole project install binds to that install's project" do
    connection = legacy_connection(install(@alpha, "TALPHA"), "C0ALPHA001")

    backfill

    assert_equal @alpha.id, connection.reload.project_id
  end

  test "a company-wide install's connection stays company-wide" do
    conv = connect_chat_channel(company: @company, integration: install(nil, "TCW"), external_id: "C0SHARED01", name: "shared")
    connection = ChatChannelConnection.find_by!(chat_conversation: conv, company: @company)

    backfill

    assert_nil connection.reload.project_id
  end

  test "a connection stays company-wide when the company runs several installs of the workspace" do
    company_wide = install(nil, "TAMB")
    install(@alpha, "TAMB")
    connection = legacy_connection(company_wide, "C0AMBIG001")

    backfill

    assert_nil connection.reload.project_id
  end
end

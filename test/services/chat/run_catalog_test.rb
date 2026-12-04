# frozen_string_literal: true

require "test_helper"

# Picking the install a chat-started run records against: the project's own when
# it has one, otherwise the company-wide one that serves it
# (docs/design/shared-chat-workspaces.md §12).
class Chat::RunCatalogTest < ActiveSupport::TestCase
  setup do
    stub_slack_client!
    @owner = create(:user, :with_company)
    @company = @owner.companies.first
    @alpha = create(:project, owner: @owner, company: @company, name: "alpha")
    fake_slack.team_id = "T1"
  end

  def install(project)
    Slack::IntegrationService.new(company: @company, connected_by: @owner, project: project, company_wide: project.nil?)
                             .create_from_oauth(code: SecureRandom.hex)
  end

  test "a project with its own install records against that install, not the company-wide one" do
    company_wide = install(nil)
    alpha_install = install(@alpha)

    assert_equal alpha_install, Chat::RunCatalog.install_for(company_wide, @alpha)
  end

  test "a project without its own install records against the company-wide one" do
    company_wide = install(nil)
    beta = create(:project, owner: @owner, company: @company, name: "beta")

    assert_equal company_wide, Chat::RunCatalog.install_for(company_wide, beta)
  end
end

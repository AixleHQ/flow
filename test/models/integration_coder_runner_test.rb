# frozen_string_literal: true

require "test_helper"

# What a runner's form offers and links on a Coder integration (runner-coder.md §12, DESIGN.md §2.6).
class IntegrationCoderRunnerTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @other_project = create(:project, company: @company, owner: @user)
    @shared = create(:integration, :coder, :active, company: @company, connected_by: @user, name: "B shared")
    @own = create(:integration, :coder, :active, company: @company, connected_by: @user, project: @project, name: "A own")
    create(:integration, :coder, :active, company: @company, connected_by: @user, project: @other_project, name: "Elsewhere")
    create(:integration, :coder, company: @company, connected_by: @user, name: "Inactive")
    create(:integration, :coder, :active, company: create(:company), name: "Foreign")
  end

  test "a company runner is offered the company-wide active Coder integrations only" do
    assert_equal [ @shared ], Integration.coder_for_runner(company: @company).to_a
  end

  test "a project's runner is offered its project's and the company-wide ones" do
    assert_equal [ @own, @shared ], Integration.coder_for_runner(company: @company, project: @project).to_a
  end

  test "the workspace link is the Coder URL, the account and the workspace name" do
    assert_equal "https://coder.example.com/@test-user/pool-abc", @shared.coder_workspace_url("pool-abc")
  end

  test "there is no workspace link without a name, an account or a web address" do
    assert_nil @shared.coder_workspace_url(nil)
    @shared.update!(settings: @shared.settings.except("coder_username"))
    assert_nil @shared.coder_workspace_url("pool-abc")
    @own.credentials_data = { coder_url: "ssh://coder.example.com", session_token: "x" }
    assert_nil @own.coder_workspace_url("pool-abc")
  end
end

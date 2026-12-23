# frozen_string_literal: true

require "test_helper"

module Github
  class IntegrationServiceTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @user = create(:user, :admin, company: @company)
      @project = create(:project, company: @company, owner: @user)
    end

    def service(company: @company, connected_by: @user, project: @project)
      Github::IntegrationService.new(company: company, connected_by: connected_by, project: project)
    end

    # Fake at the app-owned GitHub boundary (testing doctrine R3): stub the real
    # constant and hand back FakeGithub::TokenService so no Octokit call is made.
    def stub_token_service(installation: nil, identity: nil, verify_error: nil, repository_count: nil)
      options = { installation: installation, identity: identity, verify_error: verify_error, repository_count: repository_count }.compact
      fake = FakeGithub::TokenService.new(**options)
      Github::TokenService.stubs(:new).returns(fake)
      fake
    end

    test "happy path: persists an active project integration from the verified installation" do
      fake = stub_token_service

      integration = nil
      assert_difference("Integration.count", 1) do
        integration = service.create(installation_id: "12345")
      end

      assert integration.persisted?
      assert integration.valid?, integration.errors.full_messages.to_sentence
      assert_equal "active", integration.status.to_s
      assert_equal "github", integration.provider.to_s
      assert_equal "acme-corp", integration.name
      assert_equal @company.id, integration.company_id
      assert_equal @user.id, integration.connected_by_id
      assert_equal @project.id, integration.project_id
      assert_equal "12345", integration.credentials_data["installation_id"]
      assert_equal "Organization", integration.settings["account_type"]
      assert_equal "Organization", integration.settings["target_type"]
      assert fake.called?(:verify_installation)
    end

    test "reflects the verified installation account info in name and settings" do
      stub_token_service(installation: {
        id: 999,
        account_login: "octocat",
        account_type: "User",
        target_type: "User",
        permissions: { contents: "read" }
      })

      integration = service.create(installation_id: "67890")

      assert integration.active?
      assert_equal "octocat", integration.name
      assert_equal "User", integration.settings["account_type"]
      assert_equal "User", integration.settings["target_type"]
      # Recorded separately from the display name: Repository checks every
      # attached repo's owner against it, because a clone token is scoped by
      # repo NAME within this account.
      assert_equal "octocat", integration.reload.github_account_login
    end

    # ----- PAT mode -----

    test "create_with_pat persists an active connection with no installation" do
      fake = stub_token_service
      project = create(:project, company: @company, owner: @user)

      integration = nil
      assert_difference("Integration.count", 1) do
        integration = Github::IntegrationService.new(
          company: @company, connected_by: @user, project: project
        ).create_with_pat(personal_access_token: "ghp_developer_token")
      end

      assert integration.persisted?
      assert integration.active?
      assert integration.github_pat?
      assert_equal "octodev", integration.name
      assert_equal "pat", integration.reload.github_auth_mode
      assert_equal "octodev", integration.github_account_login
      assert_equal %w[repo], integration.settings["token_scopes"]
      assert_equal "ghp_developer_token", integration.github_personal_access_token
      assert_nil integration.installation_id
      assert fake.called?(:verify_token)
    end

    test "create_with_pat records no token_scopes for a fine-grained token" do
      stub_token_service(identity: { id: 7, account_login: "octodev", account_type: "User", scopes: nil })

      integration = service.create_with_pat(personal_access_token: "github_pat_x")

      assert integration.active?
      assert_nil integration.settings["token_scopes"]
    end

    # The whole point of the mode: it works where the deployment has no GitHub
    # App at all, so nothing may consult Settings.github.
    test "create_with_pat works with no GitHub App configured" do
      Settings.github.stubs(:app_id).returns(nil)
      Settings.github.stubs(:app_slug).returns(nil)
      stub_request(:get, "https://api.github.com/user")
        .to_return(status: 200, headers: { "Content-Type" => "application/json", "X-OAuth-Scopes" => "repo" },
                   body: { id: 4_242, login: "octodev", type: "User" }.to_json)

      integration = service.create_with_pat(personal_access_token: "ghp_developer_token")

      assert integration.active?
      assert_equal "octodev", integration.name
    end

    test "create_with_pat does not persist a connection for a token GitHub rejects" do
      stub_token_service(verify_error: Github::TokenService::AuthenticationError.new("GitHub rejected this token"))

      integration = nil
      assert_no_difference("Integration.count") do
        integration = service.create_with_pat(personal_access_token: "ghp_revoked")
      end

      refute_predicate integration, :persisted?
      refute_predicate integration, :active?
      assert_equal "GitHub rejected this token", integration.settings["error"]
    end

    # Re-pasting is how a PAT connection is repaired, so it must replace the
    # token on the row a project already has rather than stack a second one.
    test "create_with_pat replaces the token on an existing PAT connection" do
      stub_token_service
      project = create(:project, company: @company, owner: @user)
      service = Github::IntegrationService.new(company: @company, connected_by: @user, project: project)

      first = service.create_with_pat(personal_access_token: "ghp_old")

      second = nil
      assert_no_difference("Integration.count") do
        second = service.create_with_pat(personal_access_token: "ghp_new")
      end

      assert_equal first.id, second.id
      assert_equal "ghp_new", second.reload.github_personal_access_token
    end

    # A typo on re-connect must not take a working connection down: the row is
    # left alone, token and all.
    test "a rejected re-connect leaves the stored token intact" do
      stub_token_service
      project = create(:project, company: @company, owner: @user)
      service = Github::IntegrationService.new(company: @company, connected_by: @user, project: project)
      existing = service.create_with_pat(personal_access_token: "ghp_working")

      stub_token_service(verify_error: Github::TokenService::AuthenticationError.new("Bad credentials"))
      rejected = service.create_with_pat(personal_access_token: "ghp_typo")

      assert existing.reload.active?
      assert_equal "ghp_working", existing.github_personal_access_token
      # The attempt reports as failed even though the row it targeted is still
      # active from last time — otherwise a rejected re-paste reads as success.
      refute_predicate rejected, :active?
      assert_equal "Bad credentials", rejected.settings["error"]
    end

    # An App installation is a different kind of connection and keeps its own
    # row — a project can hold both.
    test "create_with_pat leaves an App installation in the same project alone" do
      stub_token_service
      project = create(:project, company: @company, owner: @user)
      service = Github::IntegrationService.new(company: @company, connected_by: @user, project: project)
      app_integration = service.create(installation_id: "12345")

      assert_difference("Integration.count", 1) do
        service.create_with_pat(personal_access_token: "ghp_developer_token")
      end

      assert app_integration.reload.github_app?
    end

    test "coerces a non-string installation_id to a string in credentials" do
      stub_token_service

      integration = service.create(installation_id: 12_345)

      assert integration.persisted?
      assert_equal "12345", integration.credentials_data["installation_id"]
    end

    # ----- Installation claims -----
    #
    # Every customer installs the same App and its JWT can read every
    # installation, so "it exists" says nothing about whose it is.

    test "an installation another company has connected cannot be connected again" do
      stub_token_service
      connect_elsewhere("77777")

      integration = service.create(installation_id: "77777")

      assert_not integration.persisted?
      assert_includes integration.errors.full_messages, "This GitHub installation is already connected to another workspace"
    end

    test "with the installer confirmed by GitHub, one installation can serve two companies" do
      stub_token_service
      other_company = connect_elsewhere("77777")
      Github::InstallationOwnership.stubs(:enforced?).returns(true)
      ownership = mock("ownership")
      ownership.stubs(:includes?).with("77777").returns(true)
      ownership.stubs(:reach).with("77777").returns({ "total" => 3, "repositories" => every_repository })
      Github::InstallationOwnership.stubs(:new).with(code: "oauth-code").returns(ownership)

      integration = service.create(installation_id: "77777", oauth_code: "oauth-code")

      assert integration.persisted?
      assert integration.active?
      assert_equal [ other_company.id, @company.id ].sort,
                   Integration.where(provider: :github, github_installation_id: 77_777, status: "active").pluck(:company_id).sort
    end

    # FakeGithub::TokenService says the installation covers three repositories.
    def every_repository
      %w[api web docs].each_with_index.map { |name, index| { "id" => index + 1, "name" => name } }
    end

    def linked_by_someone_who_reaches(repositories, installation_id: "55555", total: repositories.size)
      Github::InstallationOwnership.stubs(:enforced?).returns(true)
      reach = { "total" => total, "repositories" => repositories }
      ownership = Github::InstallationOwnership.new(installations: [ { "id" => installation_id.to_i, "reach" => reach } ])
      service.create(installation_id: installation_id, ownership: ownership)
    end

    test "someone who reaches every repository of the installation links all of it" do
      stub_token_service

      integration = linked_by_someone_who_reaches(every_repository)

      assert integration.active?
      assert_nil integration.github_repository_scope
    end

    test "someone who reaches part of the installation links that part, not the rest" do
      stub_token_service

      integration = linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      assert integration.active?
      assert_equal [ { "id" => 2, "name" => "web" } ], integration.reload.github_repository_scope
    end

    test "someone who sees the installation but reaches none of its repositories links nothing" do
      stub_token_service

      integration = linked_by_someone_who_reaches([])

      assert_not integration.persisted?
      assert_match(/cannot push to any repository/, integration.settings["error"])
    end

    test "when the installation's size cannot be read, nothing is linked" do
      Github::TokenService.stubs(:new).returns(
        FakeGithub::TokenService.new(token_error: Github::TokenService::AuthenticationError.new("GitHub said no"))
      )

      integration = linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      assert_not integration.persisted?
      assert_match(/Could not confirm which repositories/, integration.settings["error"])
    end

    # #test repairs a connection in error in place; one saved without its linker's
    # scope would come back covering the whole installation.
    test "a link that fails to verify is saved with the scope of the person who linked it" do
      stub_token_service(verify_error: Github::TokenService::AuthenticationError.new("GitHub said no"))

      integration = linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      assert integration.error?
      assert_equal [ { "id" => 2, "name" => "web" } ], integration.reload.github_repository_scope
    end

    test "a re-link by someone who reaches all of it widens the connection to all of it, and one by someone who reaches less leaves it so" do
      stub_token_service
      linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      widened = linked_by_someone_who_reaches(every_repository)
      assert_nil widened.reload.github_repository_scope
      assert_not widened.github_scope_kept

      again = linked_by_someone_who_reaches([ { "id" => 3, "name" => "docs" } ])
      assert_equal widened, again
      assert again.active?
      assert again.github_scope_kept
      assert_nil again.reload.github_repository_scope
    end

    test "a re-link by someone who reaches other repositories adds them to the connection" do
      stub_token_service
      linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      integration = linked_by_someone_who_reaches([ { "id" => 3, "name" => "docs" } ])

      assert_equal %w[docs web], integration.reload.github_repository_scope.pluck("name").sort
      assert integration.github_scope_kept
    end

    # GitHub refuses a token that names a repository the installation does not cover.
    test "a re-link drops a repository the installation no longer covers" do
      stub_token_service
      linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" }, { "id" => 9, "name" => "deleted" } ])

      integration = linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      assert_equal [ { "id" => 2, "name" => "web" } ], integration.reload.github_repository_scope
      assert_not integration.github_scope_kept
    end

    test "a re-link that would cover more than one token can be narrowed to leaves the connection as it was" do
      stub_token_service(repository_count: 900)
      before = linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      refused = linked_by_someone_who_reaches((1000..1499).map { |id| { "id" => id, "name" => "repo-#{id}" } })

      assert_not refused.persisted?
      assert_match(/more than 500 repositories/, refused.settings["error"])
      assert_equal [ { "id" => 2, "name" => "web" } ], before.reload.github_repository_scope
      assert before.active?
    end

    test "a connection in error takes the scope of the person who links it again" do
      stub_token_service
      linked_by_someone_who_reaches(every_repository).update!(status: :error)

      integration = linked_by_someone_who_reaches([ { "id" => 2, "name" => "web" } ])

      assert integration.active?
      assert_equal [ { "id" => 2, "name" => "web" } ], integration.reload.github_repository_scope
    end

    test "someone who reaches more of it than one token can be narrowed to, but not all of it, links nothing" do
      Github::TokenService.stubs(:new).returns(FakeGithub::TokenService.new(repository_count: 900))

      integration = linked_by_someone_who_reaches(nil, total: 600)

      assert_not integration.persisted?
      assert_match(/more than 500 repositories/, integration.settings["error"])
    end

    test "with the App's OAuth client configured, a new installation needs the installer's confirmation" do
      stub_token_service
      Github::InstallationOwnership.stubs(:enforced?).returns(true)
      ownership = mock("ownership")
      ownership.stubs(:includes?).with("88888").returns(false)
      Github::InstallationOwnership.stubs(:new).with(code: nil).returns(ownership)

      integration = service.create(installation_id: "88888")

      assert_not integration.persisted?
      assert_match(/Could not confirm/, integration.settings["error"])
    end

    # ----- Test connection -----

    test "test repairs a connection GitHub still answers for" do
      stub_token_service
      integration = service.create(installation_id: "12345")
      integration.update_columns(status: "error", settings: integration.settings.merge("error" => "Bad credentials"))

      result = service.test(integration)

      assert_equal :active, result[:status]
      integration.reload
      assert integration.active?
      assert_nil integration.settings["error"]
      assert_equal "acme-corp", integration.github_account_login
    end

    test "test takes down a connection whose installation is gone" do
      stub_token_service
      integration = service.create(installation_id: "12345")
      stub_token_service(verify_error: Github::TokenService::AuthenticationError.new("it was uninstalled"))

      result = service.test(integration)

      assert_equal :error, result[:status]
      assert_equal "it was uninstalled", result[:message]
      assert_equal "error", integration.reload.status.to_s
      assert_equal "it was uninstalled", integration.settings["error"]
    end

    test "test reports a suspended installation and records why" do
      stub_token_service
      integration = service.create(installation_id: "12345")
      stub_token_service(installation: FakeGithub::TokenService::DEFAULT_INSTALLATION
                                         .merge(suspended_at: "2026-09-30T12:00:00Z"))

      result = service.test(integration)

      assert_equal :error, result[:status]
      integration.reload
      assert_equal "error", integration.status.to_s
      assert_equal "suspended", integration.settings["installation_state"]
      assert_equal Github::InstallationEvents::SUSPENDED, integration.settings["error"]
    end

    # An outage says nothing about the credential, so it must not take a
    # working connection down.
    test "test leaves the status alone when GitHub does not answer" do
      stub_token_service
      integration = service.create(installation_id: "12345")
      stub_token_service(verify_error: Github::TokenService::UnavailableError.new("GitHub did not answer: 502"))

      result = service.test(integration)

      assert_equal :error, result[:status]
      assert integration.reload.active?
    end

    test "a GitHub that does not answer while an installation is set up again leaves the working connection as it was" do
      stub_token_service
      integration = service.create(installation_id: "12345")
      settings = integration.reload.settings
      stub_token_service(verify_error: Github::TokenService::UnavailableError.new("GitHub did not answer: timeout"))

      result = service.create(installation_id: "12345")

      assert_equal "GitHub did not answer: timeout", result.settings["error"]
      assert_not result.active?
      assert integration.reload.active?
      assert_equal settings, integration.settings
    end

    test "test checks a token connection's token" do
      fake = stub_token_service
      integration = service.create_with_pat(personal_access_token: "ghp_developer_token")

      result = service.test(integration)

      assert_equal :active, result[:status]
      assert_equal 2, fake.calls_to(:verify_token).size
      assert_equal %w[repo], integration.reload.settings["token_scopes"]
    end

    test "reconnecting the installation keeps the projects it covers and records what GitHub granted" do
      stub_token_service(installation: FakeGithub::TokenService::DEFAULT_INSTALLATION.merge(
        permissions: { organization_projects: "write", issues: "write" }
      ))
      first = service.create(installation_id: "12345")
      first.update!(settings: first.settings.merge("github_projects" => [ { "id" => "PVT_kwDOroadmap" } ]))

      again = service.create(installation_id: "12345")

      assert_equal first.id, again.id
      assert_equal [ "PVT_kwDOroadmap" ], again.reload.settings["github_projects"].pluck("id")
      assert_equal({ "organization_projects" => "write", "issues" => "write" }, again.settings["app_permissions"])
    end

    test "choosing projects provisions their trackers and detaches the ones dropped" do
      github = stub_github_projects!
      integration = create(:integration, :github_projects, :active, company: @company, project: @project, connected_by: @user)

      service.configure_projects(integration, project_ids: [ FakeGithub::ProjectsApi::ROADMAP, FakeGithub::ProjectsApi::OPS ])

      assert_equal %w[Ops Roadmap], ProjectTracker.for_project(@project).order(:name).pluck(:name)
      assert_equal "Status", integration.reload.settings["github_projects"].last["status_field"]
      assert_equal [ "app" ], integration.tracker_subscriptions.pluck(:strategy)

      service.configure_projects(integration, project_ids: [ FakeGithub::ProjectsApi::OPS ])

      assert_equal({ "Ops" => "active", "Roadmap" => "detached" }, ProjectTracker.for_project(@project).pluck(:name, :status).to_h)
      assert_equal 3, github.calls_to(:project).size
    end

    test "the picker asks GitHub for the installation's permissions and says when Projects is missing" do
      stub_github_projects!
      stub_token_service(installation: FakeGithub::TokenService::DEFAULT_INSTALLATION.merge(permissions: { contents: "read" }))
      integration = create(:integration, :github_projects, :active, company: @company, project: @project, connected_by: @user)

      error = assert_raises(Github::IntegrationService::ConfigurationError) { service.available_projects(integration) }

      assert_match(/not been granted the Projects and Issues permissions on acme-corp/, error.message)
      assert_equal({ "contents" => "read" }, integration.reload.settings["app_permissions"])
    end

    test "a project without its status field, or a user installation, cannot be chosen" do
      stub_github_projects!
      integration = create(:integration, :github_projects, :active, company: @company, project: @project, connected_by: @user)
      integration.settings["github_projects"][0]["status_field"] = "Stage"
      integration.save!

      error = assert_raises(Github::IntegrationService::ConfigurationError) do
        service.configure_projects(integration, project_ids: [ FakeGithub::ProjectsApi::ROADMAP ])
      end
      assert_match(/no single-select field named Stage/, error.message)

      integration.update!(settings: integration.settings.merge("account_type" => "User"))
      assert_raises(Github::IntegrationService::ConfigurationError) { service.available_projects(integration) }
    end

    private

    def connect_elsewhere(installation_id)
      other_company = create(:company)
      admin = create(:user, :admin, company: other_company)
      service(company: other_company, connected_by: admin, project: create(:project, company: other_company, owner: admin))
        .create(installation_id: installation_id)
      other_company
    end
  end
end

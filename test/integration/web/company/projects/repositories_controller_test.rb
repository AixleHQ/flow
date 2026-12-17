# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::RepositoriesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  test "index renders repositories page" do
    get company_project_repositories_path(@project)
    assert_inertia_page "Projects/Repositories/RepositoriesPage"
  end

  test "the edit dialog is handed the repository's branches" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    repo = create(:repository, full_name: "org/app", scope: @project, integration: integration)
    branches = Struct.new(:names) { def list_branches(_full_name) = names }.new(%w[main release])
    RepositoryService.stubs(:for).with(integration).returns(branches)

    # The dialog's own request: a partial reload naming the prop the way the client sees it.
    get company_project_repositories_path(@project, edit_repo_id: repo.id),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Repositories/RepositoriesPage",
                   "X-Inertia-Partial-Data" => "editBranches" }

    assert_equal %w[main release], response.parsed_body.dig("props", "editBranches")
    assert_nil response.parsed_body.dig("props", "repositories"), "a partial reload returns only what it asked for"
  end

  test "create redirects on success" do
    integration = create(:integration, company: @company, connected_by: @user)
    RepositoryService.stubs(:for).returns(FakeGithub::RepositoryService.new(integration))

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "org/proj-repo", source_branch: "main", integration_id: integration.id }
    }
    assert_response :redirect

    repo = Repository.find_by(full_name: "org/proj-repo")
    assert_equal "https://github.com/org/proj-repo.git", repo.clone_url
  end

  test "a repository the connection can see but not clone is refused, with what to grant" do
    integration = create(:integration, company: @company, connected_by: @user)
    fake = FakeGithub::RepositoryService.new(integration,
                                             refused: { "acme/app" => "Resource not accessible by personal access token" })
    RepositoryService.stubs(:for).with(integration).returns(fake)

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "acme/app", source_branch: "main", integration_id: integration.id }
    }

    assert_redirected_to company_project_repositories_path(@project)
    assert_nil Repository.find_by(full_name: "acme/app")
    assert_match(/cannot read acme\/app.*"Resource not accessible by personal access token".*Contents: Read/,
                 Array(session["inertia_errors"][:full_name]).join)
  end

  # A classic token in an organization that forbids classic tokens: the repository is in
  # the token's list, and GitHub refuses the lookup as well as the clone.
  test "a repository whose lookup GitHub refuses is not added, and says why" do
    integration = create(:integration, company: @company, connected_by: @user)
    reason = "`corp` forbids access via a personal access token (classic)."
    fake = FakeGithub::RepositoryService.new(integration, refused: { "corp/kb" => reason })
    RepositoryService.stubs(:for).with(integration).returns(fake)

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "corp/kb", source_branch: "main", integration_id: integration.id }
    }

    assert_nil Repository.find_by(full_name: "corp/kb")
    assert_match(/cannot read corp\/kb.*forbids access via a personal access token \(classic\)/,
                 Array(session["inertia_errors"][:full_name]).join)
  end

  test "the branch picker says why GitHub refused to list a repository's branches" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    reason = "`corp` forbids access via a personal access token (classic)."
    RepositoryService.stubs(:for).with(integration)
                     .returns(FakeGithub::RepositoryService.new(integration, refused: { "corp/kb" => reason }))

    get company_project_repositories_path(@project, integration_id: integration.id, repo: "corp/kb"),
        headers: picker_reload("availableBranches,availableBranchesError")

    assert_equal [], response.parsed_body.dig("props", "availableBranches")
    assert_equal "GitHub refused access to corp/kb: #{reason}", response.parsed_body.dig("props", "availableBranchesError")
  end

  test "the repository picker says why the list is short when the code host could not be asked" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    reason = "GitLab did not answer, so the list is incomplete. Try again in a minute."
    listing = Struct.new(:error) { def list_available = raise(error) }
                    .new(RepositoryService::ListingFailed.new(reason, partial: [ { full_name: "acme/api", default_branch: "main" } ]))
    RepositoryService.stubs(:for).with(integration).returns(listing)

    get company_project_repositories_path(@project, integration_id: integration.id),
        headers: picker_reload("availableRepos,availableReposError")

    props = response.parsed_body["props"]
    assert_equal [ "acme/api" ], props["availableRepos"].pluck("fullName")
    assert_equal reason, props["availableReposError"]
  end

  test "the branch picker says why the code host could not list branches, without listing the repositories again" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    reason = "GitHub did not answer, so no branches could be listed. Try again in a minute."
    host = Struct.new(:error) do
      def list_available = raise("the branch reload listed the repositories")
      def list_branches(_full_name) = raise(error)
    end
    RepositoryService.stubs(:for).with(integration).returns(host.new(RepositoryService::ListingFailed.new(reason)))

    get company_project_repositories_path(@project, integration_id: integration.id, repo: "corp/kb"),
        headers: picker_reload("availableBranches,availableBranchesError")

    assert_equal [], response.parsed_body.dig("props", "availableBranches")
    assert_equal reason, response.parsed_body.dig("props", "availableBranchesError")
  end

  # Through the real GitHub adapter: the WebMock stubs are GitHub's side of the picker.
  test "the repository picker stops listing once a slow GitHub has used up the request's time" do
    integration = build(:integration, :github_pat, :active, company: @company, connected_by: @user)
    integration.credentials_data = { personal_access_token: "ghp_developer_token" }
    integration.save!
    second_page = "https://api.github.com/user/repos?affiliation=owner,collaborator,organization_member&per_page=100&page=2"
    stub_request(:get, "https://api.github.com/user/repos")
      .with(query: { affiliation: "owner,collaborator,organization_member", per_page: 100 })
      .to_return(lambda { |_request|
        Current.provider_deadline -= Http::Deadline.web_limit
        { status: 200, headers: { "Content-Type" => "application/json", "Link" => %(<#{second_page}>; rel="next") },
          body: [ { full_name: "acme/api", default_branch: "main" } ].to_json }
      })

    get company_project_repositories_path(@project, integration_id: integration.id),
        headers: picker_reload("availableRepos,availableReposError")

    props = response.parsed_body["props"]
    assert_equal [ "acme/api" ], props["availableRepos"].pluck("fullName")
    assert_equal "GitHub did not answer, so the list is incomplete. Try again in a minute.", props["availableReposError"]
    assert_not_requested :get, second_page
  end

  test "the repository picker carries no error when the repositories are listed" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    RepositoryService.stubs(:for).with(integration).returns(FakeGithub::RepositoryService.new(integration))

    get company_project_repositories_path(@project, integration_id: integration.id),
        headers: picker_reload("availableRepos,availableReposError")

    props = response.parsed_body["props"]
    assert_not_empty props["availableRepos"]
    assert props.key?("availableReposError"), "a cleared error must reach the client, or the last one stays"
    assert_nil props["availableReposError"]
  end

  test "a page that asks the code host may spend 5 seconds sleeping on its retries, no more" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    budgets = []
    listing = Struct.new(:budgets) { def list_available = (budgets << Current.retry_wait_left) && [] }.new(budgets)
    RepositoryService.stubs(:for).with(integration).returns(listing)

    get company_project_repositories_path(@project, integration_id: integration.id)

    assert_equal [ 5.0 ], budgets
  end

  test "the branch picker carries no error when the branches are listed" do
    integration = create(:integration, :active, company: @company, connected_by: @user)
    RepositoryService.stubs(:for).with(integration).returns(FakeGithub::RepositoryService.new(integration))

    get company_project_repositories_path(@project, integration_id: integration.id, repo: "acme/app"),
        headers: picker_reload("availableBranches,availableBranchesError")

    props = response.parsed_body["props"]
    assert_equal %w[main develop], props["availableBranches"]
    assert props.key?("availableBranchesError"), "a cleared error must reach the client, or the last one stays"
    assert_nil props["availableBranchesError"]
  end

  test "a repository added through a connection takes its visibility from the code host" do
    integration = create(:integration, company: @company, connected_by: @user)
    RepositoryService.stubs(:for).with(integration).returns(FakeGithub::RepositoryService.new(integration))

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "acme/infra", source_branch: "develop", integration_id: integration.id }
    }

    assert Repository.find_by(full_name: "acme/infra").is_private
  end

  test "a repository whose visibility cannot be looked up is still added" do
    integration = create(:integration, company: @company, connected_by: @user)
    RepositoryService.stubs(:for).raises(Github::TokenService::ConfigurationError, "GitHub App ID not configured")

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "acme/infra", source_branch: "develop", integration_id: integration.id }
    }

    assert_not Repository.find_by!(full_name: "acme/infra").is_private
  end

  test "another company's connection is never asked about a repository" do
    other = create(:company)
    foreign = create(:integration, company: other, connected_by: create(:user, company: other))
    RepositoryService.expects(:for).never

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "acme/infra", source_branch: "develop", integration_id: foreign.id }
    }

    assert_nil Repository.find_by(full_name: "acme/infra")
  end

  test "a Bitbucket repository takes its name, privacy and UUIDs from Bitbucket, not from the request" do
    with_bitbucket_settings
    stub_bitbucket!
    integration = create(:integration, :bitbucket, :active, company: @company, project: @project)

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "acme/forged", integration_id: integration.id, external_id: FakeBitbucket::Api::REPOSITORY_UUID,
                    is_private: false }
    }

    repo = Repository.find_by!(full_name: "acme/api")
    assert_equal FakeBitbucket::Api::REPOSITORY_UUID, repo.external_id
    assert_equal FakeBitbucket::Api::WORKSPACE_UUID, repo.external_organization_id
    assert_equal FakeBitbucket::Api::PROJECT_UUID, repo.external_project_id
    assert_equal "https://bitbucket.org/acme/api.git", repo.clone_url
    assert_equal "main", repo.source_branch
    assert repo.is_private
  end

  test "a Bitbucket repository the connection cannot see is refused with the reason" do
    with_bitbucket_settings
    stub_bitbucket!
    integration = create(:integration, :bitbucket, :active, company: @company, project: @project)

    assert_no_difference("Repository.count") do
      post company_project_repositories_path(@project), params: {
        repository: { full_name: "acme/missing", integration_id: integration.id }
      }
    end
    assert_match(/no such resource/, Array(session["inertia_errors"][:full_name]).to_sentence)
  end

  test "the Azure picker names each repository after itself and its project" do
    with_azure_devops_enabled
    integration = create(:integration, :azure_devops, :active, company: @company, project: @project)
    stub_azure_devops!(integration: integration)

    get company_project_repositories_path(@project, integration_id: integration.id),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Repositories/RepositoriesPage",
                   "X-Inertia-Partial-Data" => "availableRepos" }

    repo = response.parsed_body.dig("props", "availableRepos").sole
    assert_equal [ "azure_devops:contoso/Customer Platform/api", "api (Customer Platform)" ],
                 repo.values_at("fullName", "displayName")
  end

  test "the Bitbucket picker carries each repository's UUID" do
    with_bitbucket_settings
    stub_bitbucket!
    integration = create(:integration, :bitbucket, :active, company: @company, project: @project)

    get company_project_repositories_path(@project, integration_id: integration.id),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Repositories/RepositoriesPage",
                   "X-Inertia-Partial-Data" => "availableRepos" }

    assert_equal [ { "fullName" => "acme/api", "displayName" => "acme/api", "defaultBranch" => "main",
                     "externalId" => FakeBitbucket::Api::REPOSITORY_UUID } ],
                 response.parsed_body.dig("props", "availableRepos")
  end

  test "the GitLab picker is empty, not an error, when GitLab does not answer" do
    Settings.stubs(:gitlab).returns(OpenStruct.new(endpoint: "https://gitlab.com/api/v4"))
    integration = create(:integration, :gitlab, :active, company: @company, project: @project)
    stub_request(:get, "https://gitlab.com/api/v4/projects").with(query: hash_including({})).to_raise(Net::OpenTimeout)

    get company_project_repositories_path(@project, integration_id: integration.id),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Repositories/RepositoriesPage",
                   "X-Inertia-Partial-Data" => "availableRepos" }

    assert_response :success
    assert_empty response.parsed_body.dig("props", "availableRepos")
  end

  test "create attaches a verified public repository without an integration" do
    fake = FakePublicRepositoryService.new
    PublicRepositoryService.stubs(:new).returns(fake)

    assert_difference("Repository.count", 1) do
      post company_project_repositories_path(@project), params: {
        repository: { public_url: "https://github.com/rails/rails", purpose: "Reference" }
      }
    end
    assert_response :redirect

    repo = Repository.find_by(full_name: "rails/rails")
    assert repo.public_source?
    assert_equal "https://github.com/rails/rails.git", repo.clone_url
    assert_equal "main", repo.source_branch
    assert_equal "Reference", repo.purpose
    assert_equal [ "https://github.com/rails/rails" ], fake.calls
  end

  test "create keeps the requested branch for a public repository" do
    PublicRepositoryService.stubs(:new).returns(FakePublicRepositoryService.new)

    post company_project_repositories_path(@project), params: {
      repository: { public_url: "https://github.com/rails/rails", source_branch: "7-1-stable" }
    }

    assert_equal "7-1-stable", Repository.find_by(full_name: "rails/rails").source_branch
  end

  test "create reports why a public repository could not be attached" do
    error = PublicRepositoryService::NotFound.new("Repository not found on GitHub, or it is not public")
    PublicRepositoryService.stubs(:new).returns(FakePublicRepositoryService.new(error: error))

    assert_no_difference("Repository.count") do
      post company_project_repositories_path(@project), params: {
        repository: { public_url: "https://github.com/acme/nope" }
      }
    end
    assert_response :redirect
    assert_equal "Repository not found on GitHub, or it is not public", session["inertia_errors"][:public_url]
  end

  test "create ignores a client-supplied clone url" do
    integration = create(:integration, company: @company, connected_by: @user)

    post company_project_repositories_path(@project), params: {
      repository: { full_name: "org/proj-repo", source_branch: "main", integration_id: integration.id,
                     clone_url: "https://attacker.example/evil.git" }
    }

    assert_equal "https://github.com/org/proj-repo.git", Repository.find_by(full_name: "org/proj-repo").clone_url
  end

  test "update redirects on success" do
    integration = create(:integration, company: @company, connected_by: @user)
    repo = create(:repository, integration: integration, scope: @project)

    patch company_project_repository_path(@project, repo), params: {
      repository: { source_branch: "develop" }
    }
    assert_response :redirect
  end

  test "destroy redirects" do
    integration = create(:integration, company: @company, connected_by: @user)
    repo = create(:repository, integration: integration, scope: @project)

    delete company_project_repository_path(@project, repo)
    assert_response :redirect
  end

  private

  # The picker's own request: a partial reload naming the props the way the client sees them.
  def picker_reload(keys)
    { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/Repositories/RepositoriesPage",
      "X-Inertia-Partial-Data" => keys }
  end
end

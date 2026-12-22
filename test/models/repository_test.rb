# frozen_string_literal: true

require "test_helper"

class RepositoryTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :employee, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @integration = create(:integration, :github, :active, company: @company, connected_by: @user)
  end

  # ====== Validations ======

  test "valid repository with project scope" do
    repo = build(:repository, scope: @project, integration: @integration)
    assert { repo.valid? }
  end

  test "full_name must be present" do
    repo = build(:repository, full_name: nil, scope: @project, integration: @integration)
    assert { !repo.valid? }
    assert { repo.errors[:full_name].present? }
  end

  test "full_name must be in owner/repo format" do
    repo = build(:repository, full_name: "invalid", scope: @project, integration: @integration)
    assert { !repo.valid? }

    repo.full_name = "owner/repo"
    assert { repo.valid? }
  end

  test "full_name allows dots hyphens and underscores" do
    repo = build(:repository, full_name: "my.org/my_repo-name.v2", scope: @project, integration: @integration)
    assert { repo.valid? }
  end

  test "full_name unique within scope" do
    create(:repository, full_name: "org/app", scope: @project, integration: @integration)
    dup = build(:repository, full_name: "org/app", scope: @project, integration: @integration)
    assert { !dup.valid? }
    assert { dup.errors[:full_name].present? }
  end

  test "same full_name in different scopes is allowed" do
    other_project = create(:project, company: @company, owner: @user)
    create(:repository, full_name: "org/app", scope: other_project, integration: @integration)
    project_repo = build(:repository, full_name: "org/app", scope: @project, integration: @integration)
    assert { project_repo.valid? }
  end

  test "source_branch must be present" do
    repo = build(:repository, source_branch: nil, scope: @project, integration: @integration)
    assert { !repo.valid? }
  end

  test "clone_url must be present" do
    repo = build(:repository, clone_url: nil, full_name: nil, scope: @project, integration: @integration)
    assert { !repo.valid? }
    assert { repo.errors[:clone_url].present? }
  end

  test "scope_type must be Project" do
    repo = build(:repository, scope: @project, integration: @integration)
    assert { repo.valid? }

    repo.scope = @company
    assert { !repo.valid? }

    repo.scope_type = "User"
    assert { !repo.valid? }
  end

  test "integration must be a code host" do
    linear = create(:integration, :linear, company: @company, connected_by: @user)
    repo = build(:repository, scope: @project, integration: linear)

    assert { !repo.valid? }
    assert { repo.errors[:integration].present? }
  end

  test "github repository owner must match the installation account when it is known" do
    @integration.update!(settings: { "account_login" => "acme" })

    mismatched = build(:repository, full_name: "other-org/app", scope: @project, integration: @integration)
    assert { !mismatched.valid? }
    assert_match(/acme/, mismatched.errors[:full_name].to_sentence)

    matching = build(:repository, full_name: "ACME/app", scope: @project, integration: @integration)
    assert { matching.valid? }
  end

  test "a connection narrowed to some repositories cannot have another of the installation's attached" do
    @integration.update!(settings: { "account_login" => "acme", "repository_scope" => [ { "id" => 7, "name" => "web" } ] })

    outside = build(:repository, full_name: "acme/payroll", scope: @project, integration: @integration)
    assert { !outside.valid? }
    assert_match(/not one of the repositories/, outside.errors[:full_name].to_sentence)

    assert { build(:repository, full_name: "acme/Web", scope: @project, integration: @integration).valid? }
  end

  test "owner is not checked against installations that never recorded an account" do
    repo = build(:repository, full_name: "any-org/app", scope: @project, integration: @integration)
    assert { repo.valid? }
  end

  # A personal access token reaches every repository its owner can see, across
  # every organization they belong to — so the owner of an attached repository
  # has nothing to do with the token holder's own login. Checking it would
  # refuse exactly the organization repositories the token was pasted for.
  test "owner is not checked against the account a personal access token acts as" do
    pat_integration = create(:integration, :github_pat, :active, company: @company, connected_by: @user)

    repo = build(:repository, full_name: "some-org/service", scope: @project, integration: pat_integration)

    assert repo.valid?, repo.errors.full_messages.to_sentence
    assert_equal "pat", pat_integration.github_auth_mode
  end

  # ====== Public sources ======

  test "public repository is valid without an integration" do
    repo = build(:repository, :public_source, full_name: "rails/rails",
                 clone_url: "https://github.com/rails/rails.git", scope: @project)

    assert repo.valid?, repo.errors.full_messages.to_sentence
    assert repo.public_source?
    assert_equal "github", repo.provider
  end

  test "public repository is forced to non-private" do
    repo = create(:repository, :public_source, full_name: "rails/rails", is_private: true,
                  clone_url: "https://github.com/rails/rails.git", scope: @project)

    assert_equal false, repo.is_private # rubocop:disable Minitest/RefuteFalse
  end

  test "public clone_url must be the anonymous https url of full_name on an allowlisted host" do
    [
      "https://evil.com/rails/rails.git",
      "http://github.com/rails/rails.git",
      "https://user:token@github.com/rails/rails.git",
      "https://github.com/other/repo.git",
      "https://github.com/rails/rails.git?x=1",
      "https://github.com:8443/rails/rails.git"
    ].each do |clone_url|
      repo = build(:repository, :public_source, full_name: "rails/rails", clone_url: clone_url, scope: @project)

      assert { !repo.valid? }
      assert repo.errors[:clone_url].present?, "expected #{clone_url} to be rejected"
    end
  end

  test "public gitlab repository derives its provider from the clone host" do
    repo = build(:repository, :public_source, full_name: "group/sub/app",
                 clone_url: "https://gitlab.com/group/sub/app.git", scope: @project)

    assert repo.valid?, repo.errors.full_messages.to_sentence
    assert_equal "gitlab", repo.provider
  end

  test "public_sources scope returns only integration-less repositories" do
    create(:repository, full_name: "org/app", scope: @project, integration: @integration)
    public_repo = create(:repository, :public_source, full_name: "rails/rails",
                         clone_url: "https://github.com/rails/rails.git", scope: @project)

    assert_equal [ public_repo.id ], Repository.public_sources.pluck(:id)
  end

  # ====== Scopes ======

  test "for_project scope" do
    other_project = create(:project, company: @company, owner: @user)
    create(:repository, full_name: "org/a", scope: other_project, integration: @integration)
    create(:repository, full_name: "org/b", scope: @project, integration: @integration)

    results = Repository.for_project(@project)
    assert_equal 1, results.count
    assert_equal "org/b", results.first.full_name
  end

  test "for_integration scope" do
    other_integration = create(:integration, :github, company: @company, connected_by: @user, name: "other")
    create(:repository, full_name: "org/a", scope: @project, integration: @integration)
    create(:repository, full_name: "org/b", scope: @project, integration: other_integration)

    results = Repository.for_integration(@integration)
    assert_equal 1, results.count
    assert_equal "org/a", results.first.full_name
  end

  # ====== visible_for_project ======

  test "visible_for_project returns the project repos" do
    create(:repository, full_name: "org/shared", scope: @project, integration: @integration)
    create(:repository, full_name: "org/app", scope: @project, integration: @integration)

    result = Repository.visible_for_project(@project)
    names = result.pluck(:full_name)

    assert_includes names, "org/shared"
    assert_includes names, "org/app"
  end

  test "visible_for_project scope_indicator via instance method" do
    create(:repository, full_name: "org/app", scope: @project, integration: @integration)

    result = Repository.visible_for_project(@project)
    project_repo = result.find_by(full_name: "org/app")

    assert_equal "project", project_repo.scope_indicator
  end

  test "visible_for_project returns ActiveRecord::Relation" do
    result = Repository.visible_for_project(@project)
    assert_kind_of ActiveRecord::Relation, result
  end

  # ====== Methods ======

  test "repo_name returns last segment" do
    repo = build(:repository, full_name: "acme/my-app")
    assert_equal "my-app", repo.repo_name
  end

  # ====== Associations ======

  test "belongs to integration" do
    repo = create(:repository, scope: @project, integration: @integration)
    assert_equal @integration, repo.integration
  end

  test "destroying integration destroys repositories" do
    create(:repository, scope: @project, integration: @integration)
    assert_difference("Repository.count", -1) do
      @integration.destroy
    end
  end
  # The integration is what clones the repository, so it has to be one the
  # repository's project may use.
  test "refuses an integration that belongs to another company" do
    project = create(:project, :standalone)
    foreign = create(:integration, company: create(:company))

    repo = build(:repository, scope: project, integration: foreign)

    assert_not repo.valid?
    assert_match(/integration_id must belong to this project/, repo.errors[:integration].join)
    assert_empty repo.errors[:full_name], "a foreign installation's account must not be echoed back"
  end

  test "refuses an integration connected to a different project of the same company" do
    project = create(:project, :standalone)
    sibling = create(:project, company: project.company, owner: project.owner)
    integration = create(:integration, company: project.company, project: sibling)

    assert_not build(:repository, scope: project, integration: integration).valid?
  end

  test "accepts a company-wide integration and one connected to the project" do
    project = create(:project, :standalone)

    assert build(:repository, scope: project, integration: create(:integration, company: project.company)).valid?
    assert build(:repository, scope: project,
                              integration: create(:integration, company: project.company, project: project)).valid?
  end

  test "the webhook secret is stored encrypted, and no plaintext copy is kept" do
    repository = create(:repository, scope: @project, webhook_secret: "hook-secret")

    row = Repository.connection.select_one("SELECT webhook_secret, encrypted_webhook_secret FROM repositories WHERE id = #{repository.id}")
    assert_nil row["webhook_secret"]
    assert_not_includes row["encrypted_webhook_secret"], "hook-secret"
    assert_equal "hook-secret", repository.reload.webhook_secret
  end

  test "a plaintext webhook secret left by the previous release is read, and the next write replaces it" do
    repository = create(:repository, scope: @project, webhook_secret: "older-secret")
    repository.update_columns(webhook_secret: "written-by-an-old-pod")
    assert_equal "written-by-an-old-pod", repository.reload.webhook_secret

    repository.update!(webhook_secret: "newest-secret")

    assert_nil repository.reload[:webhook_secret]
    assert_equal "newest-secret", repository.webhook_secret
  end

  test "clearing the webhook secret clears both copies" do
    repository = create(:repository, scope: @project, webhook_secret: "hook-secret")
    repository.update_columns(webhook_secret: "plain-copy")

    repository.reload.update!(webhook_secret: nil)

    assert_nil repository.reload.webhook_secret
    assert_nil repository.encrypted_webhook_secret
  end

  test "a webhook secret no configured key can read raises, never reads as no secret" do
    repository = create(:repository, scope: @project, webhook_secret: "hook-secret")
    repository.update_columns(encrypted_webhook_secret: "not-a-ciphertext")

    assert_raises(Encryptable::DecryptionError) { repository.reload.webhook_secret }
  end

  test "webhook_secret? says whether a hook was registered, without decrypting" do
    hooked = create(:repository, scope: @project, webhook_secret: "hook-secret")
    hooked.update_columns(encrypted_webhook_secret: "not-a-ciphertext")
    legacy = create(:repository, full_name: "group/legacy", scope: @project)
    legacy.update_columns(webhook_secret: "written-by-an-old-pod")

    assert hooked.reload.webhook_secret?
    assert legacy.reload.webhook_secret?
    assert_not create(:repository, full_name: "group/none", scope: @project).webhook_secret?
  end

  test "webhook_secret_matches? is true for the row's own secret only" do
    repository = create(:repository, scope: @project, webhook_secret: "hook-secret")

    assert repository.webhook_secret_matches?("hook-secret")
    assert_not repository.webhook_secret_matches?("other-secret")
    assert_not repository.webhook_secret_matches?("")
    assert_not repository.webhook_secret_matches?(nil)
    assert_not create(:repository, full_name: "group/none", scope: @project).webhook_secret_matches?("")
  end

  test "webhook_secret_matches? takes the plaintext secret a pod of the previous release wrote" do
    repository = create(:repository, scope: @project, webhook_secret: "older-secret")
    repository.update_columns(webhook_secret: "written-by-an-old-pod")

    assert repository.reload.webhook_secret_matches?("written-by-an-old-pod")
    assert_not repository.webhook_secret_matches?("older-secret")
  end

  test "webhook_secret_matches? is false, not an error, for a secret no configured key can read" do
    repository = create(:repository, scope: @project, webhook_secret: "hook-secret")
    repository.update_columns(encrypted_webhook_secret: "not-a-ciphertext")

    assert_not repository.reload.webhook_secret_matches?("hook-secret")
  end

  test "the webhook secret is read without its plaintext column, as after the column is dropped" do
    repository = create(:repository, scope: @project, webhook_secret: "hook-secret")
    loaded = Repository.select(Repository.column_names - [ "webhook_secret" ]).find(repository.id)

    assert_equal "hook-secret", loaded.webhook_secret
    loaded.update!(webhook_secret: "next-secret")
    assert_equal "next-secret", repository.reload.webhook_secret
  end
end

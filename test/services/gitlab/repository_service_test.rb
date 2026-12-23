# frozen_string_literal: true

require "test_helper"

module Gitlab
  # Contract test: pins Gitlab::RepositoryService against the real GitLab REST API
  # via WebMock stub_request with realistic payloads (testing doctrine R2/R4). The
  # real Gitlab::TokenService + gitlab gem run against a stubbed HTTP boundary —
  # no ::Gitlab/Gitlab::Client constant and no internal collaborator is mocked, so
  # this exercises the true request/response translation.
  class RepositoryServiceTest < ActiveSupport::TestCase
    GITLAB_API = "https://gitlab.com/api/v4"
    WEBHOOK_URL = "https://aixle.example.com/webhooks/gitlab"

    # GitLab percent-encodes "group/app" to "group%2Fapp"; tolerate either form
    # in case the HTTP stack normalizes the encoded slash.
    ENCODED_APP = %r{group(?:%2F|/)app}
    HOOKS = %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}/hooks\z}
    BRANCHES = %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}/repository/branches(?:\z|\?)}

    setup do
      @company = create(:company)
      @user = create(:user, :employee, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @integration = create(:integration, :gitlab, :active, company: @company, connected_by: @user)

      Settings.stubs(:gitlab).returns(OpenStruct.new(endpoint: GITLAB_API))
      Settings.stubs(:protocol).returns("https")
      Settings.stubs(:domain).returns("aixle.example.com")
    end

    test "list_available maps GET /projects into the adapter shape" do
      stub_request(:get, "#{GITLAB_API}/projects")
        .with(query: hash_including("membership" => "true", "per_page" => "100"))
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
          body: [
            gl_project(path: "group/app", branch: "main", visibility: "private", description: "Main app"),
            gl_project(path: "group/lib", branch: "develop", visibility: "public", description: nil)
          ].to_json)

      result = Gitlab::RepositoryService.new(@integration).list_available

      assert_equal 2, result.length
      assert_equal "group/app", result[0][:full_name]
      assert_equal "main", result[0][:default_branch]
      assert_equal "https://gitlab.com/group/app.git", result[0][:clone_url]
      assert result[0][:is_private]
      assert_equal "group/lib", result[1][:full_name]
      assert_equal false, result[1][:is_private] # rubocop:disable Minitest/RefuteFalse
    end

    test "list_available follows GitLab's next-page link past the first 100 projects" do
      next_page = "#{GITLAB_API}/projects?membership=true&page=2&per_page=100"
      stub_request(:get, "#{GITLAB_API}/projects")
        .with(query: { "membership" => "true", "per_page" => "100" })
        .to_return(status: 200,
          headers: { "Content-Type" => "application/json", "Link" => %(<#{next_page}>; rel="next") },
          body: [ gl_project(path: "group/new-app", branch: "main", visibility: "private", description: nil) ].to_json)
      stub_request(:get, "#{GITLAB_API}/projects")
        .with(query: { "membership" => "true", "page" => "2", "per_page" => "100" })
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
          body: [ gl_project(path: "group/old-app", branch: "master", visibility: "private", description: nil) ].to_json)

      result = Gitlab::RepositoryService.new(@integration).list_available

      assert_equal %w[group/new-app group/old-app], result.pluck(:full_name)
    end

    test "list_available returns [] when GitLab rejects the token" do
      stub_request(:get, "#{GITLAB_API}/projects")
        .with(query: hash_including("membership" => "true"))
        .to_return(status: 401, headers: { "Content-Type" => "application/json" },
          body: { message: "401 Unauthorized" }.to_json)

      assert_equal [], Gitlab::RepositoryService.new(@integration).list_available
    end

    test "find_repo maps GET /projects/:id into the adapter shape" do
      stub_request(:get, %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}(?:\z|\?)})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
          body: gl_project(path: "group/app", branch: "main", visibility: "private", description: "Main app").to_json)

      result = Gitlab::RepositoryService.new(@integration).find_repo("group/app")

      assert_equal "group/app", result[:full_name]
      assert_equal "main", result[:default_branch]
      assert_equal "https://gitlab.com/group/app.git", result[:clone_url]
      assert result[:is_private]
    end

    test "find_repo returns nil when the project is not found" do
      stub_request(:get, %r{\A#{Regexp.escape(GITLAB_API)}/projects/group(?:%2F|/)nonexistent(?:\z|\?)})
        .to_return(status: 404, headers: { "Content-Type" => "application/json" },
          body: { message: "404 Project Not Found" }.to_json)

      assert_nil Gitlab::RepositoryService.new(@integration).find_repo("group/nonexistent")
    end

    test "list_branches maps GET /repository/branches to branch names" do
      stub_request(:get, %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}/repository/branches})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
          body: [ gl_branch("main"), gl_branch("develop") ].to_json)

      result = Gitlab::RepositoryService.new(@integration).list_branches("group/app")

      assert_equal %w[main develop], result
    end

    # GitLab pages branches 20 at a time by default, sorted by name: a repository
    # with more lost every branch past the 20th, `develop` among them.
    test "list_branches asks for 100 a page and follows GitLab's next link to the end" do
      stub_request(:get, BRANCHES).with(query: { "per_page" => "100" })
        .to_return(status: 200, headers: json_headers.merge("Link" => next_link(page: 2)),
          body: [ gl_branch("1069-quotation-fix"), gl_branch("248-profile") ].to_json)
      stub_request(:get, BRANCHES).with(query: { "page" => "2", "per_page" => "100" })
        .to_return(status: 200, headers: json_headers, body: [ gl_branch("develop") ].to_json)

      result = Gitlab::RepositoryService.new(@integration).list_branches("group/app")

      assert_equal %w[1069-quotation-fix 248-profile develop], result
    end

    test "list_branches stops at MAX_BRANCHES however many pages GitLab links" do
      full_page = Array.new(100) { |i| gl_branch("branch-#{i}") }.to_json
      endless = stub_request(:get, BRANCHES)
        .to_return(status: 200, headers: json_headers.merge("Link" => next_link(page: 2)), body: full_page)

      result = Gitlab::RepositoryService.new(@integration).list_branches("group/app")

      assert_equal Gitlab::RepositoryService::MAX_BRANCHES, result.length
      assert_requested endless, times: Gitlab::RepositoryService::MAX_BRANCHES / 100
    end

    test "list_available tells the picker when GitLab times out, instead of listing nothing" do
      stub_request(:get, "#{GITLAB_API}/projects").with(query: hash_including({})).to_raise(Net::OpenTimeout)

      error = assert_raises(::RepositoryService::ListingFailed) { Gitlab::RepositoryService.new(@integration).list_available }

      assert_equal "GitLab did not answer, so no repositories could be listed. Try again in a minute.", error.message
    end

    test "list_available does not wait out a GitLab 429 inside a web request" do
      Current.retry_wait_left = 5.0
      throttled = stub_request(:get, "#{GITLAB_API}/projects").with(query: hash_including({}))
                                                              .to_return(status: 429, headers: { "Retry-After" => "60" })

      error = assert_raises(::RepositoryService::ListingFailed) { Gitlab::RepositoryService.new(@integration).list_available }

      assert_equal "GitLab is rate limiting this connection, so no repositories could be listed. Try again in a minute.",
                   error.message
      assert_requested throttled, times: 1
    end

    test "a job still retries a GitLab 429 after the delay GitLab names" do
      projects = stub_request(:get, "#{GITLAB_API}/projects").with(query: hash_including({}))
                                                             .to_return({ status: 429, headers: { "Retry-After" => "0" } },
                                                                        { status: 200, headers: { "Content-Type" => "application/json" },
                                                                          body: [ gl_project(path: "group/app", branch: "main", visibility: "private", description: nil) ].to_json })

      assert_equal %w[group/app], Gitlab::RepositoryService.new(@integration).list_available.pluck(:full_name)
      assert_requested projects, times: 2
    end

    test "find_repo returns nil when GitLab times out" do
      stub_request(:get, %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}\z}).to_timeout

      assert_nil Gitlab::RepositoryService.new(@integration).find_repo("group/app")
    end

    test "list_branches says GitLab did not answer instead of listing no branches" do
      stub_request(:get, BRANCHES).with(query: hash_including({})).to_raise(Net::OpenTimeout)

      error = assert_raises(::RepositoryService::ListingFailed) { Gitlab::RepositoryService.new(@integration).list_branches("group/app") }
      assert_equal "GitLab did not answer, so no branches could be listed. Try again in a minute.", error.message
    end

    test "remove does not raise when GitLab times out" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "existing-secret", gitlab_hook_id: 42)
      stub_request(:delete, hook_url(42)).to_raise(Net::OpenTimeout)

      assert_nothing_raised { Gitlab::RepositoryService.new(@integration).remove(repository) }
    end

    test "configure still raises when GitLab times out" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project)
      stub_request(:post, HOOKS).to_raise(Net::OpenTimeout)

      assert_raises(Net::OpenTimeout) { Gitlab::RepositoryService.new(@integration).configure(repository) }
    end

    test "configure registers a pipeline hook and keeps its id and secret on the repository" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project)
      stub_request(:post, HOOKS)
        .to_return(status: 201, headers: { "Content-Type" => "application/json" },
          body: gl_hook(id: 7, url: WEBHOOK_URL, pipeline_events: true).to_json)

      Gitlab::RepositoryService.new(@integration).configure(repository)
      repository.reload

      assert_equal 64, repository.webhook_secret.length
      assert_equal 7, repository.gitlab_hook_id
      assert_requested :post, HOOKS do |req|
        body = URI.decode_www_form(req.body).to_h
        body["url"] == WEBHOOK_URL && body["pipeline_events"] == "true" && body["token"] == repository.webhook_secret &&
          body["merge_requests_events"] == "true" && body["note_events"] == "true"
      end
    end

    test "a hook registered with pipeline events only is registered again with the pull-request events" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "old-secret", gitlab_hook_id: 42)
      stub_request(:get, hook_url(42)).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                                 body: gl_hook(id: 42, url: WEBHOOK_URL, pipeline_events: true).to_json)
      delete_old = stub_request(:delete, hook_url(42)).to_return(status: 204)
      stub_request(:post, HOOKS).to_return(status: 201, headers: { "Content-Type" => "application/json" },
                                           body: gl_hook(id: 43, url: WEBHOOK_URL, pipeline_events: true).to_json)

      Gitlab::RepositoryService.new(@integration).ensure_hook_events(repository)

      assert_requested delete_old
      assert_equal 43, repository.reload.gitlab_hook_id
    end

    test "a hook that already carries every event is left alone" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "kept-secret", gitlab_hook_id: 42)
      stub_request(:get, hook_url(42)).to_return(
        status: 200, headers: { "Content-Type" => "application/json" },
        body: gl_hook(id: 42, url: WEBHOOK_URL, pipeline_events: true).merge(merge_requests_events: true, note_events: true).to_json
      )

      assert_equal "kept-secret", Gitlab::RepositoryService.new(@integration).ensure_hook_events(repository)
      assert_not_requested :post, HOOKS
    end

    # Another Flow project, or another company, may have attached the same GitLab
    # project: its hook sits at the same URL and must keep working.
    test "configure leaves every other hook on the project alone" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project)
      stub_request(:post, HOOKS)
        .to_return(status: 201, headers: { "Content-Type" => "application/json" },
          body: gl_hook(id: 44, url: WEBHOOK_URL, pipeline_events: true).to_json)

      Gitlab::RepositoryService.new(@integration).configure(repository)

      assert_not_requested :get, HOOKS
      assert_not_requested :delete, %r{/hooks/\d+\z}
    end

    test "configure replaces only the hook this repository registered before" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "old-secret", gitlab_hook_id: 42)
      delete_ours = stub_request(:delete, hook_url(42)).to_return(status: 204)
      stub_request(:post, HOOKS)
        .to_return(status: 201, headers: { "Content-Type" => "application/json" },
          body: gl_hook(id: 45, url: WEBHOOK_URL, pipeline_events: true).to_json)

      Gitlab::RepositoryService.new(@integration).configure(repository)

      assert_requested delete_ours
      assert_equal 45, repository.reload.gitlab_hook_id
      assert_not_equal "old-secret", repository.webhook_secret
    end

    test "configure still registers when its earlier hook was already deleted in GitLab" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "old-secret", gitlab_hook_id: 42)
      stub_request(:delete, hook_url(42))
        .to_return(status: 404, headers: { "Content-Type" => "application/json" },
          body: { message: "404 Not found" }.to_json)
      stub_request(:post, HOOKS)
        .to_return(status: 201, headers: { "Content-Type" => "application/json" },
          body: gl_hook(id: 46, url: WEBHOOK_URL, pipeline_events: true).to_json)

      Gitlab::RepositoryService.new(@integration).configure(repository)

      assert_equal 46, repository.reload.gitlab_hook_id
    end

    test "configure points the hook at GITLAB_WEBHOOK_BASE_URL when it is set" do
      Settings.stubs(:gitlab).returns(OpenStruct.new(endpoint: GITLAB_API, webhook_base_url: "https://tunnel.example.dev/"))
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project)
      stub_request(:post, HOOKS)
        .to_return(status: 201, headers: { "Content-Type" => "application/json" },
          body: gl_hook(id: 8, url: "https://tunnel.example.dev/webhooks/gitlab", pipeline_events: true).to_json)

      Gitlab::RepositoryService.new(@integration).configure(repository)

      assert_requested :post, HOOKS do |req|
        URI.decode_www_form(req.body).to_h["url"] == "https://tunnel.example.dev/webhooks/gitlab"
      end
    end

    test "remove deletes the repository's own hook by id, whatever else is on the project" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "existing-secret", gitlab_hook_id: 42)
      delete_42 = stub_request(:delete, hook_url(42)).to_return(status: 204)

      Gitlab::RepositoryService.new(@integration).remove(repository)

      assert_requested delete_42
      assert_not_requested :get, HOOKS
    end

    # Rows registered before hook ids were kept: GitLab never returns a hook's
    # token, so a hook at our URL is only provably this row's when no other row
    # could own it.
    test "remove of a row without a kept id deletes the hooks at our URL no other row owns" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "legacy-secret")
      other_project = create(:project, company: @company, owner: @user)
      create(:repository, full_name: "group/app", integration: @integration, scope: other_project,
                          webhook_secret: "kept-secret", gitlab_hook_id: 50)
      stub_request(:get, HOOKS)
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
          body: [ gl_hook(id: 42, url: WEBHOOK_URL, pipeline_events: true),
                  gl_hook(id: 50, url: WEBHOOK_URL, pipeline_events: true),
                  gl_hook(id: 99, url: "https://ci.example.com/hook", pipeline_events: true) ].to_json)
      delete_42 = stub_request(:delete, hook_url(42)).to_return(status: 204)

      Gitlab::RepositoryService.new(@integration).remove(repository)

      assert_requested delete_42
      assert_not_requested :delete, hook_url(50)
      assert_not_requested :delete, hook_url(99)
    end

    test "remove of a row without a kept id deletes nothing while another such row names the project" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "legacy-secret")
      other_company = create(:company)
      other_user = create(:user, :employee, company: other_company)
      create(:repository, full_name: "group/app", webhook_secret: "other-legacy-secret",
                          scope: create(:project, company: other_company, owner: other_user),
                          integration: create(:integration, :gitlab, :active, company: other_company,
                                                                               connected_by: other_user))
      hooks = stub_request(:get, HOOKS)

      Gitlab::RepositoryService.new(@integration).remove(repository)

      assert_not_requested hooks
      assert_not_requested :delete, %r{/hooks/\d+\z}
    end

    test "remove deletes the hook of a row whose secret cannot be decrypted" do
      repository = create(:repository, full_name: "group/app", integration: @integration, scope: @project,
                                       webhook_secret: "old-secret", gitlab_hook_id: 42)
      repository.update_columns(encrypted_webhook_secret: "not-a-ciphertext")
      delete_42 = stub_request(:delete, hook_url(42)).to_return(status: 204)

      Gitlab::RepositoryService.new(@integration).remove(repository.reload)

      assert_requested delete_42
    end

    test "remove makes no GitLab call when webhook_secret is blank" do
      repository = create(:repository, full_name: "group/app", integration: @integration,
        scope: @project, webhook_secret: nil)

      hooks = stub_request(:get, %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}/hooks\z})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: "[]")

      Gitlab::RepositoryService.new(@integration).remove(repository)

      assert_not_requested hooks
    end

    private

    def json_headers
      { "Content-Type" => "application/json" }
    end

    def next_link(page:)
      %(<#{GITLAB_API}/projects/group%2Fapp/repository/branches?page=#{page}&per_page=100>; rel="next")
    end

    def hook_url(id)
      %r{\A#{Regexp.escape(GITLAB_API)}/projects/#{ENCODED_APP}/hooks/#{id}\z}
    end

    def gl_project(path:, branch:, visibility:, description:)
      name = path.split("/").last
      {
        id: 278_964, description: description, name: name, path: name,
        name_with_namespace: path.split("/").map(&:capitalize).join(" / "),
        path_with_namespace: path, default_branch: branch, visibility: visibility,
        http_url_to_repo: "https://gitlab.com/#{path}.git",
        ssh_url_to_repo: "git@gitlab.com:#{path}.git",
        web_url: "https://gitlab.com/#{path}",
        created_at: "2020-01-15T08:00:00.000Z", last_activity_at: "2026-07-01T12:00:00.000Z",
        namespace: { id: 100, name: "Group", path: "group", kind: "group", full_path: "group" }
      }
    end

    def gl_branch(name)
      {
        name: name, merged: false, protected: name == "main", default: name == "main",
        web_url: "https://gitlab.com/group/app/-/tree/#{name}",
        commit: {
          id: "0" * 40, short_id: "0000000", title: "Init", message: "Init",
          author_name: "Alice Smith", authored_date: "2026-06-01T00:00:00.000Z"
        }
      }
    end

    def gl_hook(id:, url:, pipeline_events:)
      {
        id: id, url: url, project_id: 278_964, push_events: false,
        pipeline_events: pipeline_events, enable_ssl_verification: true,
        created_at: "2026-06-01T00:00:00.000Z"
      }
    end
  end
end

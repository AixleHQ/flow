# frozen_string_literal: true

require "test_helper"

module Github
  # Contract test for the adapter: the two GitHub calls it makes, with the
  # payload shapes GitHub returns.
  class InstallationOwnershipTest < ActiveSupport::TestCase
    setup do
      Settings.github.stubs(:client_id).returns("Iv1.client")
      Settings.github.stubs(:client_secret).returns("client-secret")
      Settings.github.stubs(:verify_installation_owner).returns(true)
    end

    def stub_code_exchange(access_token: "ghu_user_token")
      stub_request(:post, "https://github.com/login/oauth/access_token")
        .to_return(status: 200, body: { access_token: access_token, token_type: "bearer", scope: "" }.to_json,
                   headers: { "Content-Type" => "application/json" })
    end

    def stub_user_installations(ids)
      stub_request(:get, %r{\Ahttps://api\.github\.com/user/installations})
        .with(headers: { "Authorization" => "token ghu_user_token" })
        .to_return(status: 200,
                   body: { total_count: ids.size,
                           installations: ids.map do |id|
                             { id: id, account: { login: "acme-#{id}", type: "Organization" }, repository_selection: "all",
                               target_type: "Organization", app_id: 999 }
                           end }.to_json,
                   headers: { "Content-Type" => "application/json" })
    end

    test "is enforced only when the setting is on and the App's OAuth client is configured" do
      assert InstallationOwnership.enforced?

      Settings.github.stubs(:client_secret).returns("")
      assert_not InstallationOwnership.enforced?
    end

    test "the client credentials alone do not enable the check" do
      Settings.github.stubs(:verify_installation_owner).returns(false)

      assert_not InstallationOwnership.enforced?
    end

    test "sends a person to GitHub's authorization of the App, which returns to the redirect URI with the state" do
      url = URI(InstallationOwnership.authorize_url(redirect_uri: "https://flow.example.com/company/integrations/github_setup",
                                                    state: "signed+state=="))

      assert_equal "https://github.com/login/oauth/authorize", "#{url.scheme}://#{url.host}#{url.path}"
      assert_equal({ "client_id" => "Iv1.client", "redirect_uri" => "https://flow.example.com/company/integrations/github_setup",
                     "state" => "signed+state==" }, Rack::Utils.parse_query(url.query))
    end

    test "confirms an installation the installing user can see" do
      stub_code_exchange
      stub_user_installations([ 111, 222 ])

      assert InstallationOwnership.new(code: "the-code").includes?("222")
    end

    test "the single-use code is exchanged with whatever time the request has left, and never sent with none" do
      exchange = stub_code_exchange
      stub_user_installations([ 111 ])
      Current.provider_deadline = Http::Deadline.now + 1

      assert InstallationOwnership.new(code: "the-code").includes?(111)

      Current.provider_deadline = Http::Deadline.now - 1
      assert_not InstallationOwnership.new(code: "the-code").includes?(111)
      assert_requested exchange, times: 1
    end

    test "refuses an installation the user cannot see" do
      stub_code_exchange
      stub_user_installations([ 111 ])

      assert_not InstallationOwnership.new(code: "the-code").includes?(222)
    end

    test "lists the installations the user can see, with the account each is on" do
      stub_code_exchange
      stub_user_installations([ 111, 222 ])

      assert_equal [
        { "id" => 111, "account_login" => "acme-111", "account_type" => "Organization", "repository_selection" => "all" },
        { "id" => 222, "account_login" => "acme-222", "account_type" => "Organization", "repository_selection" => "all" }
      ], InstallationOwnership.new(code: "the-code").installations
    end

    REPOSITORIES_PAGE = "https://api.github.com/user/installations/111/repositories"

    def stub_reachable_page(page, total:, rows:)
      stub_request(:get, "#{REPOSITORIES_PAGE}?page=#{page}&per_page=100")
        .with(headers: { "Authorization" => "token ghu_user_token" })
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { total_count: total, repositories: rows.map do |id, name, push = true|
                             { id: id, name: name, full_name: "acme-111/#{name}", permissions: { admin: false, push: push, pull: true } }
                           end }.to_json)
    end

    test "lists what the person can push to in an installation, page by page" do
      stub_code_exchange
      stub_user_installations([ 111 ])
      stub_reachable_page(1, total: 101, rows: (1..100).map { |i| [ i, "repo-#{i}" ] })
      stub_reachable_page(2, total: 101, rows: [ [ 101, "docs" ] ])

      reach = InstallationOwnership.new(code: "the-code").reach(111)

      assert_equal 101, reach["total"]
      assert_equal({ "id" => 101, "name" => "docs" }, reach["repositories"].last)
      assert_equal 101, reach["repositories"].size
    end

    test "a repository the person can only read is not one they reach" do
      stub_code_exchange
      stub_user_installations([ 111 ])
      stub_reachable_page(1, total: 3, rows: [ [ 1, "api", false ], [ 2, "web" ], [ 3, "docs", false ] ])

      assert_equal({ "total" => 1, "repositories" => [ { "id" => 2, "name" => "web" } ] },
                   InstallationOwnership.new(code: "the-code").reach(111))
    end

    test "a repository GitHub lists without the person's permissions is not one they reach" do
      stub_code_exchange
      stub_user_installations([ 111 ])
      stub_request(:get, "#{REPOSITORIES_PAGE}?page=1&per_page=100")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { total_count: 1, repositories: [ { id: 1, name: "api" } ] }.to_json)

      assert_equal({ "total" => 0, "repositories" => [] }, InstallationOwnership.new(code: "the-code").reach(111))
    end

    def stub_large_installation(total:, read_only: [])
      (1..total).each_slice(100).with_index(1).map do |ids, page|
        stub_reachable_page(page, total: total, rows: ids.map { |id| [ id, "repo-#{id}", read_only.exclude?(id) ] })
      end
    end

    test "past the number one token can be narrowed to, only the count is kept" do
      stub_code_exchange
      stub_user_installations([ 111 ])
      stub_large_installation(total: 650)

      assert_equal({ "total" => 650, "repositories" => nil }, InstallationOwnership.new(code: "the-code").reach(111))
    end

    test "past that number, the first repository the person cannot push to ends the listing" do
      stub_code_exchange
      stub_user_installations([ 111 ])
      pages = stub_large_installation(total: 900, read_only: [ 650 ])

      reach = InstallationOwnership.new(code: "the-code").reach(111)

      assert_nil reach["repositories"]
      assert_operator reach["total"], :<, 900
      assert_not_requested pages[7]
    end

    test "an installation GitHub will not list is kept without what the person reaches, the others with it" do
      stub_code_exchange
      stub_user_installations([ 111, 222 ])
      stub_reachable_page(1, total: 1, rows: [ [ 7, "web" ] ])
      stub_request(:get, %r{/user/installations/222/repositories}).to_return(status: 502)

      kept = InstallationOwnership.new(code: "the-code").installations_with_reach

      assert_equal [ { "total" => 1, "repositories" => [ { "id" => 7, "name" => "web" } ] }, nil ], kept.pluck("reach")
      ownership = InstallationOwnership.new(installations: kept)
      assert_equal 1, ownership.reach("111")["total"]
      assert_raises(InstallationOwnership::Error) { ownership.reach(222) }
    end

    test "a list given instead of a code is the one checked, without asking GitHub" do
      ownership = InstallationOwnership.new(installations: [ { "id" => 111, "account_login" => "acme" } ])

      assert ownership.includes?("111")
      assert_not ownership.includes?(222)
    end

    test "cannot list installations without a code, or when GitHub rejects it" do
      assert_raises(InstallationOwnership::Error) { InstallationOwnership.new(code: nil).installations }

      stub_request(:post, "https://github.com/login/oauth/access_token").to_return(status: 500)
      assert_raises(InstallationOwnership::Error) { InstallationOwnership.new(code: "the-code").installations }
    end

    test "refuses without a code, and when GitHub rejects the code" do
      assert_not InstallationOwnership.new(code: nil).includes?(222)

      stub_request(:post, "https://github.com/login/oauth/access_token")
        .to_return(status: 200, body: { error: "bad_verification_code" }.to_json,
                   headers: { "Content-Type" => "application/json" })
      assert_not InstallationOwnership.new(code: "stale").includes?(222)
    end
  end
end

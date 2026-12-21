# frozen_string_literal: true

require "test_helper"

module Gitlab
  # Contract test: pins Gitlab::TokenService against the real GitLab REST API via
  # WebMock stub_request with realistic payloads (testing doctrine R2/R4). No
  # ::Gitlab / Gitlab::Client constant is stubbed — the gitlab gem runs for real
  # against a stubbed HTTP boundary, so a vendor API change is caught here.
  class TokenServiceTest < ActiveSupport::TestCase
    GITLAB_API = "https://gitlab.com/api/v4"

    setup do
      @company = create(:company)
      @user = create(:user, :employee, company: @company)
      @integration = create(:integration, :gitlab, :active, company: @company, connected_by: @user)
      @token = @integration.credentials_data["personal_access_token"]

      Settings.stubs(:gitlab).returns(OpenStruct.new(endpoint: GITLAB_API))
    end

    test "verify_token returns parsed user info from GET /user" do
      stub_request(:get, "#{GITLAB_API}/user")
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: {
            id: 152, username: "alice", name: "Alice Smith", email: "alice@example.com",
            state: "active", web_url: "https://gitlab.com/alice",
            avatar_url: "https://gitlab.com/uploads/-/system/user/avatar/152/avatar.png",
            created_at: "2021-03-14T09:00:00.000Z", is_admin: false, can_create_project: true
          }.to_json
        )

      info = Gitlab::TokenService.new(@integration).verify_token

      assert_equal 152, info[:id]
      assert_equal "alice", info[:username]
      assert_equal "Alice Smith", info[:name]
      assert_equal "alice@example.com", info[:email]
    end

    test "client targets the configured endpoint with the PRIVATE-TOKEN header" do
      stub_request(:get, "#{GITLAB_API}/user")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
          body: { id: 1, username: "u", name: "U", email: "u@example.com" }.to_json)

      Gitlab::TokenService.new(@integration).verify_token

      assert_requested :get, "#{GITLAB_API}/user", headers: { "PRIVATE-TOKEN" => @token }
    end

    test "client bounds connecting and reading with the GitLab timeouts" do
      assert_equal({ open_timeout: Gitlab::AppConfig.open_timeout, read_timeout: Gitlab::AppConfig.read_timeout },
                   Gitlab::TokenService.new(@integration).client.httparty.slice(:open_timeout, :read_timeout))
    end

    test "nothing is sent through the gitlab gem with less time left than a write needs" do
      stub_request(:get, "#{GITLAB_API}/user").to_return(status: 200, body: "{}")
      Current.provider_deadline = Http::Deadline.now + (Http::Deadline::WRITE_FLOOR / 2)

      assert_raises(Gitlab::TokenService::ConnectionError) { Gitlab::TokenService.new(@integration).verify_token }
      assert_not_requested :get, "#{GITLAB_API}/user"
    end

    test "nothing is sent to GitLab once the web request has run out of time" do
      stub_request(:get, "#{GITLAB_API}/user").to_return(status: 200, body: "{}")
      Current.provider_deadline = Http::Deadline.now - 1

      error = assert_raises(Gitlab::TokenService::ConnectionError) { Gitlab::TokenService.new(@integration).verify_token }
      assert_match(/Could not reach GitLab/, error.message)
      assert_not_requested :get, "#{GITLAB_API}/user"
    end

    test "raises ConfigurationError when personal_access_token is blank" do
      @integration.credentials_data = {}
      @integration.save!

      service = Gitlab::TokenService.new(@integration)
      assert_raises(Gitlab::TokenService::ConfigurationError) { service.client }
    end

    test "raises AuthenticationError on 401 Unauthorized" do
      stub_request(:get, "#{GITLAB_API}/user")
        .to_return(status: 401, headers: { "Content-Type" => "application/json" },
          body: { message: "401 Unauthorized" }.to_json)

      error = assert_raises(Gitlab::TokenService::AuthenticationError) do
        Gitlab::TokenService.new(@integration).verify_token
      end
      assert_match(/GitLab rejected this token/, error.message)
    end

    test "raises AuthenticationError on 403 Forbidden" do
      stub_request(:get, "#{GITLAB_API}/user")
        .to_return(status: 403, headers: { "Content-Type" => "application/json" },
          body: { message: "403 Forbidden" }.to_json)

      error = assert_raises(Gitlab::TokenService::AuthenticationError) do
        Gitlab::TokenService.new(@integration).verify_token
      end
      assert_match(/api scope/, error.message)
    end

    test "a GitLab that answers 503 is not blamed on the endpoint setting" do
      stub_request(:get, "#{GITLAB_API}/user").to_return(status: 503, body: "")

      error = assert_raises(Gitlab::TokenService::ConnectionError) { Gitlab::TokenService.new(@integration).verify_token }
      assert_equal "GitLab did not answer. Try again in a minute.", error.message
    end

    test "raises ConnectionError when GitLab cannot be reached" do
      stub_request(:get, "#{GITLAB_API}/user").to_raise(SocketError.new("getaddrinfo: Name or service not known"))

      error = assert_raises(Gitlab::TokenService::ConnectionError) do
        Gitlab::TokenService.new(@integration).verify_token
      end
      assert_equal "Could not reach GitLab at #{GITLAB_API} (SocketError).", error.message
    end

    test "raises ConnectionError when the request times out" do
      stub_request(:get, "#{GITLAB_API}/user").to_timeout

      assert_raises(Gitlab::TokenService::ConnectionError) do
        Gitlab::TokenService.new(@integration).verify_token
      end
    end

    # GITLAB_ENDPOINT without /api/v4 reaches GitLab's web pages, not its API.
    test "raises ConnectionError when the endpoint answers with something other than the API" do
      stub_request(:get, "#{GITLAB_API}/user")
        .to_return(status: 200, headers: { "Content-Type" => "text/html" }, body: "<!DOCTYPE html><html></html>")

      error = assert_raises(Gitlab::TokenService::ConnectionError) do
        Gitlab::TokenService.new(@integration).verify_token
      end
      assert_match(/did not answer as a GitLab API/, error.message)
    end

    test "raises ConnectionError when the endpoint has no such path" do
      stub_request(:get, "#{GITLAB_API}/user")
        .to_return(status: 404, headers: { "Content-Type" => "application/json" }, body: { message: "404 Not Found" }.to_json)

      assert_raises(Gitlab::TokenService::ConnectionError) do
        Gitlab::TokenService.new(@integration).verify_token
      end
    end
  end
end

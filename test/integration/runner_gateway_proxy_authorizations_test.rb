# frozen_string_literal: true

require "test_helper"

# `POST /runner/v1/proxy-authorizations` (docs/design/agent-runtimes/runner-relay.md
# §10.3): the callback proxy's checks, answered to the runner relay, which then
# streams the request itself. The refusals are the ones of `ANY /runner/v1/proxy/*`
# (runner_gateway_proxy_test.rb), with the same header.
class RunnerGatewayProxyAuthorizationsTest < ActionDispatch::IntegrationTest
  include ProcessModeHelper::RunnerGateway

  REGISTRATION = { os: "linux", arch: "amd64", facts: {} }.freeze

  setup do
    @company = create(:company)
    @runner = create(:runner, :manual, company: @company)
    FeatureFlag.find_or_create_by!(key: "external_runners").overrides.create!(company: @company, enabled: true, reason: "test")
    @pair = registered_pair("build-01")
    @environment = RunnerEnvironment.sole
    @session = create(:runner_session, environment: @environment)
    @environment.update!(current_session: @session)
  end

  test "the session that holds the machine gets the route's address and the environment header" do
    authorize "mcp", "POST", headers: { "X-Session-Key" => @session.mcp_key }

    assert_response :ok
    assert_equal Settings.mcp.server_url, response.parsed_body["upstream"]
    assert_equal({ "X-Aixle-Runner-Environment" => @environment.id.to_s }, response.parsed_body["headers"])
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil response.headers["X-Aixle-Runner-Refusal"]
  end

  test "each credential route is authorized by its own key of the session" do
    {
      "agent-credentials" => [ "X-Agent-Key", Agents::SessionKey ],
      "git-credentials" => [ "X-Git-Key", GitCredentials::SessionKey ],
      "azure-git-credentials" => [ "X-Azure-Git-Key", AzureDevops::GitSessionKey ],
      "cloud-credentials" => [ "X-Cloud-Key", CloudAuth::SessionKey ]
    }.each do |route, (header, key)|
      authorize route, "POST", headers: { "X-Session-Id" => @session.id.to_s, header => key.generate(@session) }
      assert_response :ok, route

      authorize route, "POST", headers: { "X-Session-Id" => @session.id.to_s, header => "#{key.generate(@session)}x" }
      assert_refused :forbidden, "session_not_on_environment", route
    end
  end

  test "a prefix route's address carries the path below it, and no query" do
    authorize "assets", "GET", path: "store/ab/report%20one.pdf"

    assert_response :ok
    upstream = URI.parse(response.parsed_body["upstream"])
    assert_equal "/store/ab/report%20one.pdf", upstream.path
    assert_nil upstream.query
  end

  test "another session's key is session_not_on_environment, with the refusal header" do
    other = create(:runner_session, environment: create(:runner_environment, runner: @runner))

    authorize "mcp", "POST", headers: { "X-Session-Key" => other.mcp_key }

    assert_refused :forbidden, "session_not_on_environment"
  end

  test "a machine that holds no session is session_not_on_environment" do
    @environment.update!(current_session: nil)

    authorize "assets", "GET", path: "store/a"

    assert_refused :forbidden, "session_not_on_environment"
  end

  test "a route, method or path outside the allow-list is route_not_allowed" do
    authorize "nope", "POST"
    assert_refused :not_found, "route_not_allowed"

    authorize "mcp", "PUT", headers: { "X-Session-Key" => @session.mcp_key }
    assert_refused :not_found, "route_not_allowed"

    authorize "mcp", "POST", path: "extra", headers: { "X-Session-Key" => @session.mcp_key }
    assert_refused :not_found, "route_not_allowed"

    authorize "assets", "GET", path: "store/%2e%2e/secrets"
    assert_refused :not_found, "route_not_allowed"

    authorize "assets", "GET", path: "public/index.html"
    assert_refused :not_found, "route_not_allowed"

    authorize "", ""
    assert_refused :not_found, "route_not_allowed"
  end

  test "the common refusals carry the refusal header too" do
    authorize "mcp", "POST", headers: { "Authorization" => "Bearer aracc_unknown" }
    assert_refused :unauthorized, "invalid_token"

    authorize "mcp", "POST", headers: { "X-Aixle-Runner-Protocol" => "2" }
    assert_refused :bad_request, "unsupported_protocol"
  end

  test "a company without the flag is runners_disabled" do
    FeatureFlag.find_by!(key: "external_runners").overrides.update_all(enabled: false)

    authorize "mcp", "POST", headers: { "X-Session-Key" => @session.mcp_key }

    assert_refused :forbidden, "runners_disabled"
  end

  private

  def authorize(route, method, path: "", headers: {})
    query = { route: route, method: method, path: path }.to_query
    post "/runner/v1/proxy-authorizations?#{query}", headers: gateway_headers.merge(headers)
  end

  def assert_refused(status, error, message = nil)
    assert_response status, message
    assert_equal error, response.parsed_body["error"], message
    assert_equal error, response.headers["X-Aixle-Runner-Refusal"], message
  end

  def gateway_headers
    { "Authorization" => "Bearer #{@pair['access_token']}", "X-Aixle-Runner-Protocol" => "1",
      "X-Aixle-Runner-Version" => "1.4.0" }
  end

  def registered_pair(name)
    post "/runner/v1/register", params: REGISTRATION.merge(name: name),
                                headers: { "Authorization" => "Bearer #{Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(@runner)}",
                                           "X-Aixle-Runner-Protocol" => "1", "X-Aixle-Runner-Version" => "1.4.0" },
                                as: :json
    assert_response :created
    response.parsed_body
  end
end

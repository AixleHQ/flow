# frozen_string_literal: true

require "test_helper"

# The web app routes /runner/v1/* itself, beside MCP and /up (config/routes.rb,
# docs/design/agent-runtimes/runner-relay.md §10.4).
class RunnerRoutesTest < ActionDispatch::IntegrationTest
  RUNNER_HEADERS = { "X-Aixle-Runner-Protocol" => "1", "X-Aixle-Runner-Version" => "1.4.0" }.freeze
  GATEWAY_ENDPOINTS = [
    %w[POST /runner/v1/register], %w[DELETE /runner/v1/registration], %w[POST /runner/v1/token], %w[POST /runner/v1/check-in],
    %w[POST /runner/v1/heartbeat], %w[POST /runner/v1/tunnel-ticket], %w[POST /runner/v1/proxy-authorizations], %w[GET /runner/v1/ops], %w[POST /runner/v1/ops/1/result], %w[GET /runner/v1/releases/0.1.0/linux-amd64],
    %w[GET /runner/v1/releases/0.1.0/checksums], %w[GET /runner/v1/machine-install.sh], %w[POST /runner/v1/proxy/mcp],
    %w[GET /runner/v1/proxy/assets/store/report.pdf]
  ].freeze

  test "the web app routes /runner/v1/*, MCP and /up" do
    GATEWAY_ENDPOINTS.each do |verb, path|
      assert routed?(verb, path), "#{verb} #{path} should route in the web app"
    end
    assert routed?("POST", "/mcp")
    assert routed?("POST", "/action_mcp")
    assert routed?("GET", "/up")

    post "/runner/v1/register", headers: RUNNER_HEADERS
    assert_response :unauthorized
  end

  # The web app has no body cap of its own: the ingress applies the 2 MiB limit
  # (runner/protocol/PROTOCOL.md §2). The body is not valid JSON: if it were
  # parsed before the bearer check, the answer would be 400, not 401.
  test "an unauthenticated request with a body over 2 MiB is refused before the body is read" do
    body = "{not json" + ("x" * (2.megabytes + 1))
    post "/runner/v1/register", params: body,
                                headers: RUNNER_HEADERS.merge("CONTENT_TYPE" => "application/json")

    assert_response :unauthorized
  end

  private

  def routed?(verb, path)
    Rails.application.routes.recognize_path(path, method: verb)
    true
  rescue ActionController::RoutingError
    false
  end
end

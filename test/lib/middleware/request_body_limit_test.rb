# frozen_string_literal: true

require "test_helper"

class Middleware::RequestBodyLimitTest < ActionDispatch::IntegrationTest
  JSON_HEADERS = { "Content-Type" => "application/json", "X-Gitlab-Event" => "Pipeline Hook",
                   "X-Gitlab-Token" => "a" * 64 }.freeze

  def gitlab_body(pad) = { project: { path_with_namespace: "unknown/repo" }, pad: "x" * pad }.to_json

  # The middleware alone, in front of an app that answers 200.
  def status_of(method, path, length, type = nil)
    app = Middleware::RequestBodyLimit.new(->(_env) { [ 200, {}, [] ] })
    env = { "REQUEST_METHOD" => method, "PATH_INFO" => path, "CONTENT_LENGTH" => length.to_s }
    env["CONTENT_TYPE"] = type if type
    app.call(env).first
  end

  test "an oversized GitLab delivery is refused" do
    post "/webhooks/gitlab", params: gitlab_body(Webhooks::GitlabController::MAX_PAYLOAD_BYTES),
                             headers: JSON_HEADERS

    assert_response :content_too_large
  end

  # The router serves the endpoint under these paths as well: it squeezes repeated
  # slashes before it matches.
  test "an oversized delivery is refused under a format, a trailing slash or a doubled slash too" do
    body = gitlab_body(Webhooks::GitlabController::MAX_PAYLOAD_BYTES)

    %w[/webhooks/gitlab.json /webhooks/gitlab/ /webhooks//gitlab /webhooks/stripe.json
       /webhooks/trackers/app/jira.json].each do |path|
      post path, params: body, headers: JSON_HEADERS

      assert_response :content_too_large, path
    end
    # An integration request would read `//webhooks` as a host.
    assert_equal 413, status_of("POST", "//webhooks/gitlab", body.bytesize)
  end

  test "a GitLab delivery under the limit reaches the controller" do
    post "/webhooks/gitlab", params: gitlab_body(64.kilobytes), headers: JSON_HEADERS

    assert_response :unauthorized
  end

  test "the tracker, Azure DevOps and Stripe endpoints are refused at their own limits" do
    body = { pad: "x" * 512.kilobytes }.to_json

    %w[/webhooks/trackers/some-token /webhooks/trackers/app/jira /webhooks/azure_devops/some-endpoint /webhooks/stripe].each do |path|
      post path, params: body, headers: { "Content-Type" => "application/json" }

      assert_response :content_too_large, path
    end
  end

  test "a webhook's limit holds whatever the body's type, and GitHub's is GitHub's own cap" do
    github = Webhooks::GithubController::MAX_PAYLOAD_BYTES

    assert_equal 200, status_of("POST", "/webhooks/github", github, "application/json")
    assert_equal 413, status_of("POST", "/webhooks/github", github + 1, "application/json")
    assert_equal 413, status_of("POST", "/webhooks/stripe", Webhooks::StripeController::MAX_PAYLOAD_BYTES + 1)
  end

  # Rails parses it before any controller can look at who is asking.
  test "a JSON body over the limit is refused on any path, before Rails parses it" do
    post "/login", params: { email: "a@example.com", pad: "x" * Middleware::RequestBodyLimit::JSON_BYTES }.to_json,
                   headers: { "Content-Type" => "application/json" }

    assert_response :content_too_large
  end

  test "every type Rails parses as JSON is held to the limit, and other bodies are left to their readers" do
    over = Middleware::RequestBodyLimit::JSON_BYTES + 1

    [ "application/json", "application/json; charset=utf-8", "APPLICATION/JSON", "application/problem+json",
      "text/x-json" ].each do |type|
      assert_equal 413, status_of("PATCH", "/api/v1/projects/1/workflows/2", over, type), type
    end
    [ "multipart/form-data; boundary=x", "application/octet-stream", "message/rfc822", "text/plain", nil ].each do |type|
      assert_equal 200, status_of("POST", "/api/v1/assets", over, type), type.inspect
    end
    assert_equal 200, status_of("POST", "/webhooks/email/raw", 40.megabytes, "message/rfc822")
  end

  test "MCP takes a page passed inline" do
    mcp = Middleware::RequestBodyLimit::MCP_JSON_BYTES

    %w[/mcp /action_mcp].each do |path|
      assert_equal 200, status_of("POST", path, mcp, "application/json"), path
      assert_equal 413, status_of("POST", path, mcp + 1, "application/json"), path
    end
    assert_equal 413, status_of("POST", "/mcp-oauth/token", Middleware::RequestBodyLimit::JSON_BYTES + 1, "application/json")
  end

  test "an oversized request never reaches the app behind the middleware" do
    app = Middleware::RequestBodyLimit.new(->(_env) { flunk "the app was called" })

    status, = app.call("REQUEST_METHOD" => "POST", "PATH_INFO" => "/webhooks/gitlab", "CONTENT_LENGTH" => 3.megabytes.to_s)

    assert_equal 413, status
  end

  test "it sits ahead of the middleware that parse or read the request" do
    stack = Rails.application.middleware.map(&:klass)

    assert_operator stack.index(Middleware::RequestBodyLimit), :<, stack.index(ActionDispatch::Executor)
  end

  test "a body under its limit, a webhook it does not name, and a GET are passed on" do
    assert_equal 200, status_of("POST", "/webhooks/slack/events", 50.megabytes)
    assert_equal 200, status_of("POST", "/webhooks/gitlabs", 50.megabytes)
    assert_equal 200, status_of("GET", "/webhooks/gitlab", 50.megabytes)
    assert_equal 200, status_of("POST", "/webhooks/slack/events", Middleware::RequestBodyLimit::JSON_BYTES, "application/json")
    assert_equal 413, status_of("POST", "/webhooks/slack/events", Middleware::RequestBodyLimit::JSON_BYTES + 1, "application/json")
  end

  test "a request without a length is passed on" do
    app = Middleware::RequestBodyLimit.new(->(_env) { [ 200, {}, [] ] })

    assert_equal 200, app.call("REQUEST_METHOD" => "POST", "PATH_INFO" => "/webhooks/gitlab", "CONTENT_TYPE" => "application/json").first
  end
end

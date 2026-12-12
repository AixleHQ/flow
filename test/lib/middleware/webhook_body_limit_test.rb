# frozen_string_literal: true

require "test_helper"

class Middleware::WebhookBodyLimitTest < ActionDispatch::IntegrationTest
  JSON_HEADERS = { "Content-Type" => "application/json", "X-Gitlab-Event" => "Pipeline Hook",
                   "X-Gitlab-Token" => "a" * 64 }.freeze

  def gitlab_body(pad) = { project: { path_with_namespace: "unknown/repo" }, pad: "x" * pad }.to_json

  test "an oversized GitLab delivery is refused" do
    post "/webhooks/gitlab", params: gitlab_body(Webhooks::GitlabController::MAX_PAYLOAD_BYTES),
                             headers: JSON_HEADERS

    assert_response :content_too_large
  end

  # The router serves the endpoint under these paths as well.
  test "an oversized delivery is refused under a format or a trailing slash too" do
    body = gitlab_body(Webhooks::GitlabController::MAX_PAYLOAD_BYTES)

    %w[/webhooks/gitlab.json /webhooks/gitlab/ /webhooks/stripe.json /webhooks/trackers/app/jira.json].each do |path|
      post path, params: body, headers: JSON_HEADERS

      assert_response :content_too_large, path
    end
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

  # Rails parses a JSON body ahead of every controller callback, so a refusal
  # only comes before the parse if the request never reaches Rails.
  test "an oversized delivery never reaches the app behind the middleware" do
    app = Middleware::WebhookBodyLimit.new(->(_env) { flunk "the app was called" })

    status, = app.call("REQUEST_METHOD" => "POST", "PATH_INFO" => "/webhooks/gitlab", "CONTENT_LENGTH" => 3.megabytes.to_s)

    assert_equal 413, status
  end

  test "it sits ahead of the middleware that parse or read the request" do
    stack = Rails.application.middleware.map(&:klass)

    assert_operator stack.index(Middleware::WebhookBodyLimit), :<, stack.index(ActionDispatch::Executor)
  end

  test "other endpoints and other methods are left alone" do
    app = Middleware::WebhookBodyLimit.new(->(_env) { [ 200, {}, [] ] })
    call = ->(method, path) { app.call("REQUEST_METHOD" => method, "PATH_INFO" => path, "CONTENT_LENGTH" => 50.megabytes.to_s).first }

    assert_equal 200, call.("POST", "/webhooks/email/raw")
    assert_equal 200, call.("POST", "/webhooks/github")
    assert_equal 200, call.("POST", "/webhooks/gitlabs")
    assert_equal 200, call.("GET", "/webhooks/gitlab")
    assert_equal 413, call.("POST", "/webhooks/gitlab")
  end

  test "a request without a length is passed on" do
    app = Middleware::WebhookBodyLimit.new(->(_env) { [ 200, {}, [] ] })

    assert_equal 200, app.call("REQUEST_METHOD" => "POST", "PATH_INFO" => "/webhooks/gitlab").first
  end
end

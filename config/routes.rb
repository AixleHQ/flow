# frozen_string_literal: true

# Every process routes /runner/v1/* (docs/design/agent-runtimes/runner-relay.md
# §10.4): the web app serves the runner gateway's endpoints itself. The
# AIXLE_PROCESS_MODE branch stays until the gateway's Puma is gone (row 26e):
# config/puma_runner_gateway.rb sets it to `runner_gateway`, and that process
# routes /runner/v1/* and /up only.
Rails.application.routes.draw do
  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  if ENV["AIXLE_PROCESS_MODE"] == "runner_gateway"
    draw :runner_gateway
  else
    draw :runner_gateway
    draw :mcp
    draw :client_api
    draw :web
  end
end

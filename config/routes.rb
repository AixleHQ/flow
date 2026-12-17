# frozen_string_literal: true

# The web app serves /runner/v1/* itself (docs/design/agent-runtimes/runner-relay.md
# §10.4): config/routes/runner_gateway.rb is drawn first, beside the other route files.
Rails.application.routes.draw do
  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  draw :runner_gateway
  draw :mcp
  draw :client_api
  draw :web
end

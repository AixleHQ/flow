# frozen_string_literal: true

# The runner gateway (docs/design/agent-runtimes/DESIGN.md §6): the JSON API
# aixle-runner calls with a bearer token. Drawn by every process (config/routes.rb,
# runner-relay.md §10.4), the gateway's own Puma (config/puma_runner_gateway.rb) included.
scope "/runner/v1", module: "runner_gateway/v1", as: :runner_gateway_v1, defaults: { format: :json } do
  post "register", to: "registrations#create"
  delete "registration", to: "registrations#destroy"
  post "token", to: "tokens#create"
  post "check-in", to: "check_ins#create"
  post "heartbeat", to: "heartbeats#create"
  post "tunnel-ticket", to: "tunnel_tickets#create"
  get "ops", to: "operations#index"
  post "ops/:id/result", to: "operation_results#create", as: :op_result
  # Public: an operator downloads the binary before the machine has a token.
  # The version may carry dots and a `+`, so neither segment takes a format.
  get "releases/:version/checksums", to: "releases#checksums", as: :release_checksums,
                                     constraints: { version: %r{[^/]+} }, format: false
  get "releases/:version/:platform", to: "releases#show", as: :release,
                                     constraints: { version: %r{[^/]+}, platform: %r{[^/]+} }, format: false
  # The install script of the "Linux service" tab (add-machine.md §3.4), public for
  # the same reason. Not `install.sh`: DESIGN.md §6.2 reserves that for the Coder bootstrap.
  get "machine-install.sh", to: "machine_installs#show", as: :machine_install, format: false
  # The runner relay's authorization of a callback request (runner-relay.md §10.3):
  # the proxy's checks without its forward.
  post "proxy-authorizations", to: "proxy_authorizations#create"
  # The callback proxy (PROTOCOL.md §5.8): any method reaches the controller,
  # which passes only the allow-listed ones. `format: false` keeps a path such
  # as `store/report.json` whole.
  match "proxy/:route(/*path)", to: "proxies#forward", via: :all, as: :proxy, format: false
end

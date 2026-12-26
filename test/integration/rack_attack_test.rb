# frozen_string_literal: true

require "test_helper"

# Rack::Attack is off in the test env; these turn it on against a private store.
class RackAttackTest < ActionDispatch::IntegrationTest
  setup do
    # Throttles count in fixed windows of Time.now / period; a burst that
    # straddles a boundary on a slow runner is split across two counters.
    freeze_time
    @previous_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    Rack::Attack.enabled = true
  end

  teardown do
    Rack::Attack.enabled = false
    Rack::Attack.cache.store = @previous_store
  end

  test "guessing the operator's password is cut off like any other sign-in" do
    5.times { post "/admin/login", params: { email: "admin@operator.example", password: "guess" } }
    assert_not_equal 429, response.status

    post "/admin/login", params: { email: "admin@operator.example", password: "guess" }

    assert_response :too_many_requests
  end

  test "login brute-force by one email is cut off even when the attempt is sent as JSON" do
    # req.params does not parse a JSON body, so a per-email throttle keyed on it
    # alone let an attacker evade the limit by switching content type to
    # application/json (which sessions#create still reads). The throttle now reads
    # the JSON body too, so the email is seen whatever the content type.
    body = { email: "victim@example.com", password: "guess" }
    5.times { post "/login", params: body, as: :json }
    assert_not_equal 429, response.status

    post "/login", params: body, as: :json

    assert_response :too_many_requests
  end

  test "login_email reads the address from a JSON body, flat or nested" do
    flat = rack_request({ input: StringIO.new({ email: "A@Example.com" }.to_json), "CONTENT_TYPE" => "application/json" }, path: "/login")
    nested = rack_request({ input: StringIO.new({ user: { email: "B@Example.com" } }.to_json), "CONTENT_TYPE" => "application/json" }, path: "/login")

    assert_equal "a@example.com", Rack::Attack.login_email(flat)
    assert_equal "b@example.com", Rack::Attack.login_email(nested)
  end

  test "self-registration of MCP clients is capped per address" do
    body = { client_name: "Flood", redirect_uris: [ "http://localhost/cb" ] }
    30.times { post "/mcp-oauth/register", params: body, as: :json }
    assert_response :created

    post "/mcp-oauth/register", params: body, as: :json

    assert_response :too_many_requests
  end

  test "a query string shaped to break the sign-in throttles is answered, not a server error" do
    get "/mobileredir/openApp.jsp?user=x"
    assert_response :not_found

    get "/mobileredir/openApp.jsp?user[]=x"
    assert_response :not_found

    get "/mobileredir/openApp.jsp?user=x&user[a]=1"
    assert_response :not_found
  end

  test "the sign-in throttles key on an address, and on nothing else a query string can carry" do
    assert_equal "a@b.test", Rack::Attack.login_email(rack_request({}, path: "/login?email=A@B.test"))
    assert_equal "a@b.test", Rack::Attack.login_email(rack_request({}, path: "/login?user[email]=A@B.test"))

    assert_nil Rack::Attack.login_email(rack_request({}, path: "/login?user=x"))
    assert_nil Rack::Attack.login_email(rack_request({}, path: "/login?user[]=x"))
    assert_nil Rack::Attack.login_email(rack_request({}, path: "/login?email[]=a@b.test"))
    assert_nil Rack::Attack.login_email(rack_request({}, path: "/login?user[email][x]=1"))
    assert_nil Rack::Attack.login_email(rack_request({}, path: "/login?user=x&user[a]=1"))
    assert_nil Rack::Attack.login_email(rack_request({}, path: "/login"))
  end

  test "junk alongside a real address does not buy the guesser a fresh bucket" do
    5.times { post "/admin/login", params: { email: "admin@operator.example", password: "guess" } }
    assert_not_equal 429, response.status

    post "/admin/login?user=x", params: { email: "admin@operator.example", password: "guess" }

    assert_response :too_many_requests
  end

  test "a sign-in throttle counts every spelling of the path the router accepts" do
    body = { email: "victim@example.com", password: "guess" }
    3.times { post "/login", params: body }
    post "/login.json", params: body
    post "/login/", params: body
    assert_not_equal 429, response.status

    post "/login.json", params: body

    assert_response :too_many_requests
  end

  test "the operator's sign-in is cut off under a format suffix too" do
    body = { email: "admin@operator.example", password: "guess" }
    5.times { post "/admin/login.json", params: body }
    assert_not_equal 429, response.status

    post "/admin/login.json", params: body

    assert_response :too_many_requests
  end

  test "step-up password guessing is cut off under a format suffix" do
    10.times { post "/step_up.json", params: { password: "guess" } }
    assert_not_equal 429, response.status

    post "/step_up.json", params: { password: "guess" }

    assert_response :too_many_requests
  end

  test "magic-link mail to one address is cut off under a format suffix" do
    5.times { post "/login/magic.json", params: { email: "victim@example.com" } }
    assert_not_equal 429, response.status

    post "/login/magic.json", params: { email: "victim@example.com" }

    assert_response :too_many_requests
  end

  test "asking which sign-in methods a list of addresses has is cut off, under a format suffix too" do
    30.times { |n| post "/login/identify", params: { email: "person-#{n}@example.com" } }
    assert_not_equal 429, response.status

    post "/login/identify", params: { email: "one-more@example.com" }
    assert_response :too_many_requests

    post "/login/identify.json", params: { email: "one-more@example.com" }
    assert_response :too_many_requests
  end

  test "the email step does not use up the allowance of the sign-in that follows" do
    31.times { |n| post "/login/identify", params: { email: "person-#{n}@example.com" } }
    assert_response :too_many_requests

    post "/login", params: { email: "person@example.com", password: "guess" }

    assert_not_equal 429, response.status
  end

  test "throttles read a path as the router does" do
    {
      "/login" => "/login",
      "/login.json" => "/login",
      "/login.JSON" => "/login",
      "/login/" => "/login",
      "//login" => "/login",
      "/login.json/" => "/login",
      "/mcp.json" => "/mcp",
      "/mcp-oauth/token.json" => "/mcp-oauth/token",
      "/agents/credentials.json" => "/agents/credentials",
      "/webhooks/in/some-slug.json" => "/webhooks/in/some-slug",
      "/" => "/"
    }.each do |path, routed|
      assert_equal routed, Rack::Attack.route_path(rack_request({ "PATH_INFO" => path }, path: "/")), path
    end
  end

  test "a path that is not valid text is read, not a server error" do
    request = rack_request({ "PATH_INFO" => "/login\xFF.json".b }, path: "/")

    assert_equal "/login\xFF".b, Rack::Attack.route_path(request)
  end

  test "guessing invitation tokens from one address is cut off" do
    30.times { get "/invitations/not-a-token" }
    assert_not_equal 429, response.status

    get "/invitations/not-a-token"

    assert_response :too_many_requests
  end

  test "a generic webhook source is capped per endpoint, whichever address it posts from" do
    60.times { |i| post "/webhooks/in/some-slug", env: { "REMOTE_ADDR" => "203.0.113.#{i % 250}" } }
    assert_not_equal 429, response.status

    post "/webhooks/in/some-slug", env: { "REMOTE_ADDR" => "198.51.100.7" }
    assert_response :too_many_requests

    post "/webhooks/in/another-slug", env: { "REMOTE_ADDR" => "198.51.100.7" }
    assert_not_equal 429, response.status
  end

  test "guessing a SCIM token from one address is cut off" do
    # A deployment that publishes /scim puts a company's membership list behind
    # one bearer token and nothing else.
    60.times { |i| get "/scim/Users", headers: { "Authorization" => "Bearer ascim_guess#{i}" } }
    assert_not_equal 429, response.status

    get "/scim/Users", headers: { "Authorization" => "Bearer ascim_one-more" }

    assert_response :too_many_requests
  end

  test "SCIM is counted per credential, and the count never keys on the raw token" do
    request = rack_request({ "HTTP_AUTHORIZATION" => "Bearer ascim_secret-value" })

    key = Rack::Attack.scim_credential(request)

    assert_equal 32, key.length
    refute_includes key, "ascim_secret-value"
  end

  test "MCP calls are counted per credential, and the count never keys on the raw credential" do
    one = rack_request({ "HTTP_X_SESSION_KEY" => "123.abc" })
    same_as_bearer = rack_request({ "HTTP_AUTHORIZATION" => "Bearer 123.abc" })
    other = rack_request({ "HTTP_X_SESSION_KEY" => "456.def" })

    assert_equal Rack::Attack.mcp_credential(one), Rack::Attack.mcp_credential(same_as_bearer)
    assert_not_equal Rack::Attack.mcp_credential(one), Rack::Attack.mcp_credential(other)
    assert_not_includes Rack::Attack.mcp_credential(one), "123.abc"
    assert_nil Rack::Attack.mcp_credential(rack_request({}))
  end

  # The gateway's own routes, as its Puma draws them (config/routes.rb).
  test "the client API is capped per credential, whichever address it calls from" do
    with_throttle_limit("client-api/credential", 3) do
      3.times { |i| get "/api/client/v1/me", headers: { "Authorization" => "Bearer aoat_one" }, env: { "REMOTE_ADDR" => "203.0.113.#{i}" } }
      assert_not_equal 429, response.status

      get "/api/client/v1/me", headers: { "Authorization" => "Bearer aoat_one" }
      assert_response :too_many_requests

      get "/api/client/v1/me", headers: { "Authorization" => "Bearer aoat_other" }
      assert_not_equal 429, response.status
    end
  end

  test "registering runners from one address is cut off" do
    30.times { post "/runner/v1/register", headers: { "Authorization" => "Bearer arreg_guess" } }
    assert_not_equal 429, response.status

    post "/runner/v1/register", headers: { "Authorization" => "Bearer arreg_guess" }
    assert_response :too_many_requests

    post "/runner/v1/register", headers: { "Authorization" => "Bearer arreg_guess" }, env: { "REMOTE_ADDR" => "198.51.100.7" }
    assert_not_equal 429, response.status
  end

  # The relay forwards a runner's read from its own address and puts the runner's in
  # X-Forwarded-For (runner-relay.md §10.2.2): the throttle must count the runner.
  test "the runner gateway's address throttle counts the address the relay forwarded, from a trusted peer only" do
    address = Rack::Attack.throttles.fetch("runner-gateway/ip")
    counted = lambda do |remote_addr, forwarded|
      env = Rack::MockRequest.env_for("/runner/v1/ops", "REMOTE_ADDR" => remote_addr, "HTTP_X_FORWARDED_FOR" => forwarded)
      address.block.call(Rack::Attack::Request.new(env))
    end

    assert_equal "203.0.113.9", counted.call("10.42.1.7", "203.0.113.9")
    assert_equal "203.0.113.9", counted.call("10.42.1.7", "203.0.113.9, 10.42.0.3")
    assert_equal "198.51.100.20", counted.call("198.51.100.20", "203.0.113.9"), "an untrusted peer chooses nothing"
  end

  # Behind the load balancer the peer is the ingress pod, and X-Forwarded-For ends with
  # the client's address, which the balancer appended, and the balancer's own.
  test "the sign-in throttle counts the address the load balancer saw, whatever the client writes" do
    address = Rack::Attack.throttles.fetch("login/ip")
    counted = lambda do |headers|
      env = Rack::MockRequest.env_for("/login", { method: "POST", "REMOTE_ADDR" => "10.10.5.9",
                                                  "HTTP_X_FORWARDED_FOR" => "198.51.100.7, 10.10.101.4" }.merge(headers))
      address.block.call(Rack::Attack::Request.new(env))
    end

    assert_equal "198.51.100.7", counted.call({})
    assert_equal "198.51.100.7", counted.call("HTTP_FORWARDED" => "for=203.0.113.9")
    assert_equal "198.51.100.7", counted.call("HTTP_X_REAL_IP" => "203.0.113.9")
    assert_equal "198.51.100.7", counted.call("HTTP_X_FORWARDED_FOR" => "203.0.113.9, 198.51.100.7, 10.10.101.4")
  end

  test "a configured RUNNERS_TRUSTED_PROXIES range is trusted: a peer inside it is counted by its forwarded address, one outside it is not" do
    address = Rack::Attack.throttles.fetch("runner-gateway/ip")
    counted = lambda do |remote_addr, forwarded|
      env = Rack::MockRequest.env_for("/runner/v1/ops", "REMOTE_ADDR" => remote_addr, "HTTP_X_FORWARDED_FOR" => forwarded)
      address.block.call(Rack::Attack::Request.new(env))
    end
    default_filter = Rack::Request.ip_filter

    # 100.64.0.0/10 is not a private range: Rack does not trust it by default.
    assert_equal "100.64.1.5", counted.call("100.64.1.5", "203.0.113.9")

    Rack::Request.ip_filter = RunnerTrustedProxies.ip_filter(default_filter, RunnerTrustedProxies.parse("100.64.0.0/10"))
    assert_equal "203.0.113.9", counted.call("100.64.1.5", "203.0.113.9"), "a peer inside the range is a proxy"
    assert_equal "198.51.100.20", counted.call("198.51.100.20", "203.0.113.9"), "a peer outside the range chooses nothing"
    assert_equal "203.0.113.9", counted.call("10.42.1.7", "203.0.113.9"), "the private ranges stay trusted"
  ensure
    Rack::Request.ip_filter = default_filter
  end

  # The two runner-gateway caps are exercised at a lower limit: 600 and 3000 requests through the
  # whole stack took 76 s and 12 s. The numbers themselves are pinned by the next test.
  test "the runner gateway's caps are 600 a minute per credential and 3000 per address" do
    credential = Rack::Attack.throttles.fetch("runner-gateway/credential")
    address = Rack::Attack.throttles.fetch("runner-gateway/ip")

    assert_equal [ 600, 60 ], [ credential.limit, credential.period ]
    assert_equal [ 3000, 60 ], [ address.limit, address.period ]
  end

  test "the runner gateway is capped per credential, whichever address it calls from" do
    with_throttle_limit("runner-gateway/credential", 6) do
      6.times { |i| post "/runner/v1/token", headers: { "Authorization" => "Bearer arref_one" }, env: { "REMOTE_ADDR" => "203.0.113.#{i}" } }
      assert_not_equal 429, response.status

      post "/runner/v1/token", headers: { "Authorization" => "Bearer arref_one" }
      assert_response :too_many_requests

      post "/runner/v1/token", headers: { "Authorization" => "Bearer arref_other" }
      assert_not_equal 429, response.status
    end
  end

  # The tunnel's ticket is a gateway request (runner-relay.md §3.1): the relay's own
  # upgrade is not throttled, so this is where minting tickets is bounded.
  test "tunnel tickets count against the runner gateway's per-credential cap" do
    600.times { |i| post "/runner/v1/tunnel-ticket", headers: { "Authorization" => "Bearer aracc_one" }, env: { "REMOTE_ADDR" => "203.0.113.#{i % 250}" } }
    assert_not_equal 429, response.status

    post "/runner/v1/tunnel-ticket", headers: { "Authorization" => "Bearer aracc_one" }
    assert_response :too_many_requests

    post "/runner/v1/tunnel-ticket", headers: { "Authorization" => "Bearer aracc_other" }
    assert_not_equal 429, response.status
  end

  # A new bearer value per request earns a new per-token bucket, so the address
  # is what bounds it. No protocol header: the gateway answers 400 before any
  # lookup, which keeps the burst cheap, and the throttle runs ahead of it.
  test "the runner gateway is capped per address, whatever bearer value each request sends" do
    with_throttle_limit("runner-gateway/ip", 30) do
      30.times { |i| post "/runner/v1/token", headers: { "Authorization" => "Bearer arref_guess#{i}" } }
      assert_not_equal 429, response.status

      post "/runner/v1/token", headers: { "Authorization" => "Bearer arref_one-more" }
      assert_response :too_many_requests

      post "/runner/v1/token", headers: { "Authorization" => "Bearer arref_one-more" }, env: { "REMOTE_ADDR" => "198.51.100.7" }
      assert_not_equal 429, response.status
    end
  end

  test "the runner gateway count never keys on the raw token" do
    key = Rack::Attack.runner_credential(rack_request({ "HTTP_AUTHORIZATION" => "Bearer aracc_secret-value" }, path: "/runner/v1/registration"))

    assert_equal 32, key.length
    assert_not_includes key, "aracc_secret-value"
    assert_nil Rack::Attack.runner_credential(rack_request({}, path: "/runner/v1/register"))
  end

  test "member invites and re-sends are what the invite limit counts" do
    assert Rack::Attack.member_invite?(rack_request({}, method: "POST", path: "/company/acme/members"))
    assert Rack::Attack.member_invite?(rack_request({}, method: "POST", path: "/company/acme/members/12/resend"))
    assert_not Rack::Attack.member_invite?(rack_request({}, method: "PATCH", path: "/company/acme/members/12"))
    assert_not Rack::Attack.member_invite?(rack_request({}, method: "GET", path: "/company/acme/members"))
  end

  private

  # Runs the block with one throttle's limit lowered, keeping its discriminator and period.
  def with_throttle_limit(name, limit)
    original = Rack::Attack.throttles.fetch(name)
    Rack::Attack.throttle(name, limit: limit, period: original.period, &original.block)
    yield
  ensure
    Rack::Attack.throttles[name] = original
  end

  def rack_request(headers, method: "POST", path: "/mcp")
    Rack::Attack::Request.new(Rack::MockRequest.env_for(path, { method: method }.merge(headers)))
  end
end

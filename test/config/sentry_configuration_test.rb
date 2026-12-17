# frozen_string_literal: true

require "test_helper"

# The configuration every process shares (config/initializers/sentry.rb). Built
# on a fresh Sentry::Configuration so nothing depends on the test process having
# initialized Sentry at all.
class SentryConfigurationTest < ActiveSupport::TestCase
  def configured
    config = Sentry::Configuration.new
    SentryConfiguration.apply(config, dsn: nil)
    config
  end

  # Captures through a real hub and client, the way a deployed process sends, into the
  # SDK's own in-memory transport.
  def sent_events
    config = configured
    config.dsn = "http://public@sentry.test/1"
    config.environment = "production"
    config.background_worker_threads = 0
    config.transport.transport_class = Sentry::DummyTransport
    client = Sentry::Client.new(config)
    yield Sentry::Hub.new(client, Sentry::Scope.new)
    client.transport.events
  end

  test "a script that crashes `rails runner` is not reported, any other error is" do
    events = sent_events do |hub|
      # What sentry-rails' runner hook sends from its at_exit.
      hub.capture_exception(NoMethodError.new("undefined method 'project_id'"), tags: { source: "runner" })
      hub.capture_exception(NoMethodError.new("undefined method 'steps'"), tags: { agent_type: "claude" })
    end

    assert_equal [ { agent_type: "claude" } ], events.map(&:tags)
  end

  test "an error event that is sent is scrubbed first" do
    request = Struct.new(:data, :cookies, :headers, :url).new(
      { "config_item" => { "value" => "sk_live_x" } }, { "_aixle_session" => "abc" }, { "Authorization" => "Bearer t" }
    )
    event = Struct.new(:tags, :request, :transaction).new({}, request)

    assert_same event, configured.before_send.call(event, {})
    assert_equal "[FILTERED]", request.data.dig("config_item", "value")
    assert_empty request.cookies
    assert_empty request.headers
  end

  test "never ships PII, and keeps the default instrumentation" do
    config = configured

    assert_equal false, config.send_default_pii # rubocop:disable Minitest/RefuteFalse
    assert_includes config.enabled_patches, :http
  end

  test "Rails log lines and SQL statements are not copied to Sentry Logs, requests are" do
    config = configured

    refute_includes config.enabled_patches, :logger
    assert_equal [ :action_controller ], config.rails.structured_logging.subscribers.keys
    assert config.rails.structured_logging.enabled
  end

  test "a request log is sent without its params and without the query string" do
    # The attributes sentry-rails' ActionControllerSubscriber logs a request with.
    log = Sentry::LogEvent.new(level: :info, body: "Web::Company::BoardTasksController#index", attributes: {
      controller: "Web::Company::BoardTasksController", action: "index", method: "GET", status: 200,
      path: "/company/projects/7/board?search=jane%40example.com", params: { "search" => "jane@example.com" }
    })

    assert_same log, configured.before_send_log.call(log)
    assert_equal(
      { controller: "Web::Company::BoardTasksController", action: "index", method: "GET", status: 200,
        path: "/company/projects/7/board" },
      log.attributes
    )
  end

  test "the OTLP ingest route is never traced" do
    sampler = configured.traces_sampler

    assert_equal false, sampler.call({ env: { "PATH_INFO" => "/api/v1/internal/usage_statistics" } }) # rubocop:disable Minitest/RefuteFalse
    assert_in_delta Settings.sentry.traces_sample_rate.to_f, sampler.call({ env: { "PATH_INFO" => "/company/projects" } })
  end

  test "request bodies are filtered, cookies and credential headers dropped" do
    request = Struct.new(:data, :cookies, :headers, :url).new(
      { "config_item" => { "value" => "sk_live_x" }, "name" => "ok" },
      { "_aixle_session" => "abc" },
      { "Authorization" => "Bearer t", "X-Session-Key" => "k", "Accept" => "json" }
    )
    event = Struct.new(:request).new(request)

    SentryConfiguration.scrub_request(event)

    assert_equal "[FILTERED]", request.data.dig("config_item", "value")
    assert_equal "ok", request.data["name"]
    assert_empty request.cookies
    assert_equal({ "Accept" => "json" }, request.headers)
  end

  test "the health check's request log is not sent" do
    log = Sentry::LogEvent.new(level: :info, body: "Rails::HealthController#show", attributes: { path: "/up" })

    assert_nil configured.before_send_log.call(log)
  end

  test "an event carries neither the query string nor the request body" do
    env = Rack::MockRequest.env_for(
      "https://flow.test/company/sessions?search=jane%40example.com", method: "POST", params: { "title" => "Call Jane" }
    )
    config = configured

    request = Sentry::RequestInterface.new(env: env, data_collection: config.data_collection,
                                           rack_env_whitelist: config.rack_env_whitelist)

    assert_equal "https://flow.test/company/sessions", request.url
    assert_nil request.query_string
    assert_nil request.data
  end

  test "breadcrumbs carry no params, no values in their SQL and no query strings" do
    before_breadcrumb = configured.before_breadcrumb
    data = ->(crumb_data) { before_breadcrumb.call(Sentry::Breadcrumb.new(data: crumb_data), {}).data }

    [ "RunnerGateway::V1::OperationResultsController", "Api::V1::Internal::UsageStatisticsController",
      "Web::Company::BoardTasksController" ].each do |controller|
      assert_equal(
        { controller: controller, action: "create", path: "/board" },
        data.call({ controller: controller, action: "create", path: "/board?search=jane", params: { "stdout" => "s3cr3t" } })
      )
    end

    assert_equal(
      { sql: "SELECT * FROM board_tasks WHERE title ILIKE ?", name: "BoardTask Load", cached: false },
      data.call({ sql: "SELECT * FROM board_tasks WHERE title ILIKE '%jane%'", name: "BoardTask Load", cached: false })
    )
    assert_equal(
      { status: 302, location: "https://flow.test/sign_in" },
      data.call({ status: 302, location: "https://flow.test/sign_in?email=jane%40example.com" })
    )
    assert_equal(
      { method: "GET", url: "https://api.example.com/search" },
      data.call({ method: "GET", url: "https://api.example.com/search?q=jane", query: "q=jane" })
    )
  end

  test "a path segment that is a credential is masked in logs, breadcrumbs and events" do
    # A `:token` segment anywhere, and whatever addresses a webhook endpoint.
    credential_segment = %r{:\w*token\b|(?<=\A/webhooks/in/|\A/webhooks/azure_devops/):\w+}
    token_routes = Rails.application.routes.routes.map { |route| route.path.spec.to_s }.grep(credential_segment)
    assert_includes token_routes, "/webhooks/in/:slug(.:format)"
    assert_includes token_routes, "/webhooks/azure_devops/:endpoint_id(.:format)"

    token_routes.each do |spec|
      path = spec.delete_suffix("(.:format)").sub(credential_segment, "s3cr3t")

      log = Sentry::LogEvent.new(level: :info, body: "request", attributes: { path: path })
      crumb = Sentry::Breadcrumb.new(data: { path: path })
      request = Sentry::RequestInterface.new(
        env: Rack::MockRequest.env_for("https://flow.test#{path}"),
        data_collection: configured.data_collection, rack_env_whitelist: []
      )
      configured.before_send_log.call(log)
      configured.before_breadcrumb.call(crumb, {})
      SentryConfiguration.scrub_request(Struct.new(:request).new(request))

      [ log.attributes[:path], crumb.data[:path], request.url ].each do |sent|
        refute_includes sent, "s3cr3t", spec
        assert_includes sent, "[token]", spec
      end
    end
  end

  test "a traced request is sent without the values in its SQL and without the credential in its path" do
    events = sent_events do |hub|
      transaction = hub.start_transaction(name: "Web::MagicLinksController#show", op: "http.server", sampled: true)
      transaction.start_child(op: "db.sql.active_record",
                              description: "SELECT * FROM board_tasks WHERE title ILIKE '%jane@example.com%'").finish
      # What sentry-rails' ControllerTransaction records on the controller span.
      controller_span = transaction.start_child(op: "view.process_action.action_controller", description: "show")
      controller_span.set_data(:path, "/login/magic/s3cr3t")
      controller_span.set_data(:params, { "token" => "s3cr3t" })
      controller_span.set_data(:method, "GET")
      controller_span.finish
      # What Transaction#finish does, for this hub rather than the process-wide one.
      hub.capture_event(hub.current_client.event_from_transaction(transaction))
    end

    spans = events.sole.spans.index_by { |span| span[:op] }
    assert_equal "SELECT * FROM board_tasks WHERE title ILIKE ?", spans["db.sql.active_record"][:description]
    assert_equal({ path: "/login/magic/[token]", method: "GET" }, spans["view.process_action.action_controller"][:data])
  end

  # What ActiveRecord hands the SDK for each statement the block runs.
  def statements_run
    statements = []
    collect = ->(*, payload) { statements << payload[:sql] unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    ActiveSupport::Notifications.subscribed(collect, "sql.active_record") { yield }
    statements
  end

  test "a statement keeps its shape and loses the values written into it" do
    company = create(:company)
    statements = statements_run do
      Company.where(Company.arel_table[:name].matches("%jane@example.com%")).where(id: company.id).limit(25).to_a
      Company.where(id: company.id).update_all([ "display_name = ?", "Jane's company" ])
      Audit.insert_all([ { action: "note", comment: "Jane's plan", created_at: Time.current } ])
    end
    masked = statements.map { |sql| SentryConfiguration.mask_sql(sql) }

    assert_equal 3, masked.size
    assert_equal 3, statements.count { |sql| sql.match?(/jane|Jane/) }
    assert_equal(
      %(SELECT "companies".* FROM "companies" WHERE "companies"."name" ILIKE ? AND "companies"."id" = $1 LIMIT $2),
      masked[0].sub(%r{ */\*.*\*/\z}, "")
    )
    assert_match(/\AUPDATE "companies" SET display_name = \? WHERE "companies"\."id" = \$1/, masked[1])
    assert_match(/\AINSERT INTO "audits" \(.+\) VALUES \(\?, \?, \?\)/, masked[2])
    masked.each { |sql| refute_match(/jane|Jane|plan|example\.com|'/, sql) }
  end

  test "the same query with other values arrives under one description" do
    statements = statements_run do
      [ "alpha", "it's beta", "50% off" ].each { |text| Company.where(Company.arel_table[:name].matches("%#{text}%")).to_a }
    end

    assert_equal 3, statements.uniq.size
    assert_equal 1, statements.map { |sql| SentryConfiguration.mask_sql(sql) }.uniq.size
  end

  test "a statement whose literals cannot be told apart is cut to its first keyword" do
    {
      "SELECT * FROM notes WHERE body = E'it\\'s jane'" => "SELECT",
      "DO $$ BEGIN RAISE NOTICE 'jane'; END $$" => "DO",
      "CREATE FUNCTION f() RETURNS text AS $fn$ SELECT 'jane' $fn$ LANGUAGE sql" => "CREATE",
      "SELECT * FROM notes WHERE body = 'jane" => "SELECT"
    }.each do |sql, expected|
      assert_equal expected, SentryConfiguration.mask_sql(sql), sql
    end
  end

  test "a rate-limit counter's cache key is not sent, other cache keys are" do
    rate_limit_key = "rack::attack:29956883:mcp/ip:203.0.113.7"
    events = sent_events do |hub|
      transaction = hub.start_transaction(name: "MCPController#handle", op: "http.server", sampled: true)
      # What sentry-rails' ActiveSupport cache subscriber records on a cache span.
      transaction.start_child(op: "cache.put").tap { |span| span.set_data("cache.key", [ rate_limit_key ]) }.finish
      transaction.start_child(op: "cache.get").tap { |span| span.set_data("cache.key", [ "feature_flags/snapshot" ]) }.finish
      hub.capture_event(hub.current_client.event_from_transaction(transaction))
    end

    spans = events.sole.spans.index_by { |span| span[:op] }
    assert_empty spans["cache.put"][:data]
    assert_equal({ "cache.key" => [ "feature_flags/snapshot" ] }, spans["cache.get"][:data])

    crumb = Sentry::Breadcrumb.new(category: "cache_write.active_support", data: { key: rate_limit_key, store: "RedisCacheStore" })
    assert_equal({ store: "RedisCacheStore" }, configured.before_breadcrumb.call(crumb, {}).data)
  end

  test "a request no controller answered is named without the credential in its path" do
    events = sent_events do |hub|
      # Rack names the transaction after PATH_INFO; only a controller renames it.
      transaction = hub.start_transaction(name: "/webhooks/in/wh-s3cr3t", op: "http.server", sampled: true)
      hub.capture_event(hub.current_client.event_from_transaction(transaction))
      hub.configure_scope { |scope| scope.set_transaction_name("/invitations/s3cr3t/accept", source: :url) }
      hub.capture_exception(RuntimeError.new("a middleware raised"))
    end

    assert_equal [ "/webhooks/in/[token]", "/invitations/[token]/accept" ], events.map(&:transaction)
  end

  test "the Referer of a reported request loses its credential and its query string" do
    env = Rack::MockRequest.env_for(
      "https://flow.test/invitations/s3cr3t/accept", method: "POST",
      "HTTP_REFERER" => "https://flow.test/invitations/s3cr3t?email=jane%40example.com", "HTTP_ACCEPT" => "text/html"
    )
    config = configured
    request = Sentry::RequestInterface.new(env: env, data_collection: config.data_collection,
                                           rack_env_whitelist: config.rack_env_whitelist)

    SentryConfiguration.scrub_request(Struct.new(:request).new(request))

    assert_equal "https://flow.test/invitations/[token]", request.headers["Referer"]
    assert_equal "text/html", request.headers["Accept"]
  end

  test "the app tokens Forge sends with every Bitbucket invocation are dropped" do
    request = Struct.new(:data, :cookies, :headers, :url).new(
      {}, {}, { "X-Forge-Oauth-System" => "app-token", "x-forge-oauth-user" => "user-token", "X-B3-Traceid" => "t" }
    )

    SentryConfiguration.scrub_request(Struct.new(:request).new(request))

    assert_equal({ "X-B3-Traceid" => "t" }, request.headers)
  end
end

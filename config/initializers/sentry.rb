# frozen_string_literal: true

# One Sentry configuration for every process. The web app initializes it here;
# bin/temporal_worker re-initializes with its own DSN through the same module —
# a second, hand-written Sentry.init is how the worker once ran 100% profiling
# and, another time, crashed on a removed option nobody updated there.
module SentryConfiguration
  # The telemetry ingest endpoint. Agent runtimes POST an OTLP envelope here every
  # couple of seconds for every live session, so it is by far the busiest route in
  # the app and by far the least interesting one to observe: it has no user, no
  # view, and one code path. Tracing and breadcrumbing it cost more than they tell.
  USAGE_INGEST_PATH = "/api/v1/internal/usage_statistics"

  # In a log attribute, a breadcrumb or a span's data: URLs lose their query
  # string, which holds what a user typed. With `send_default_pii` off the SDK
  # leaves request params and query strings out by itself; dropping them here
  # keeps that true if its data collection settings change.
  USER_INPUT_KEYS = %w[params query].freeze
  URL_KEYS = %w[path location url].freeze
  SQL_KEYS = %w[sql].freeze

  # A statement is sent with its values masked, not cut: Sentry groups spans by
  # their description, and with every span reading `SELECT` its N+1 detector
  # flagged any request that ran five queries in a row. ActiveRecord binds the
  # values of `where`, placeholders included, so they are `$1` already. A value
  # is in the text where it was written into the SQL: `update_all` with a string
  # or an array, `find_by_sql`, an Arel `matches`, a bulk insert.
  SQL_LITERAL = /'(?:[^']|'')*'|(?<![\w$])\d+(?:\.\d+)?\b/
  # Where the pattern above cannot tell a literal's end, only the first keyword
  # is sent: a quote left over, a dollar-quoted body, an `E'...'` string with
  # backslash escapes.
  SQL_UNSAFE_TO_MASK = /'|\$\w*\$|\bE\?/i

  # A rate-limit counter's cache key names who is counted: the client IP, an
  # account's email, a digest of a credential. Other cache keys are sent.
  CACHE_KEY_KEYS = %w[key cache.key].freeze
  RATE_LIMIT_KEY_PREFIX = "rack::attack"

  # Routes whose path segment is itself a credential: a sign-in, reset, invitation
  # or share link, a chat account link, a webhook address (an inbound webhook set
  # to verify nothing is fired by its address alone). The browser SDK keeps a
  # list of its own in app/frontend/shared/lib/urlScrub.ts.
  TOKEN_PATH = %r{
    /(invitations|agency_invitations|agency_proposals|share|login/magic|password/reset|
      integrations/slack/link|integrations/teams/approve|integrations/teams/link|
      webhooks/trackers|webhooks/in|webhooks/azure_devops|runner_relay/holders)/[^/?\#]+
  }x

  # Request headers that authenticate someone; never sent.
  SENSITIVE_HEADERS = %w[
    Authorization Cookie X-Session-Key X-Agent-Key X-Cloud-Key X-Azure-Git-Key X-Git-Key
    X-Forge-Oauth-System X-Forge-Oauth-User
  ].freeze

  module_function

  def apply(config, dsn:)
    running_console = Rails.const_defined?("Console")

    config.dsn = dsn
    config.release = Settings.app.version
    config.environment = Rails.env
    config.enabled_environments = %w[production staging]
    config.breadcrumbs_logger = [ :active_support_logger, :http_logger ]
    # A non-zero `exit` from `rails runner`/`rails db:*` unwinds as SystemExit and lands in
    # Sentry as an unhandled crash in `bin/rails`. The exit status is the signal to whatever
    # ran the command; it says nothing about the app, and it carries no useful stacktrace.
    config.excluded_exceptions += %w[SystemExit]
    # sentry-rails also reports any other exception that ends a `rails runner` process, tagged
    # source: runner. Nothing deployed runs `rails runner`: these are operators' one-off scripts,
    # failing in front of them, and as issues they never resolve. Only that hook sets the tag.
    config.before_send = lambda do |event, _hint|
      scrub_transaction_name(scrub_request(event)) unless event.tags[:source] == "runner"
    end

    # Off: with it on, events carry the raw request body, every cookie (the Rails
    # session among them) and the Authorization header, and spans carry the
    # UNFILTERED params — passwords, config-item values, MCP headers, OAuth codes.
    config.send_default_pii = false

    # sentry-ruby 7 removed `enable_logs` — logs are unconditionally on, so what
    # reaches Sentry Logs is decided here. Requests only, and never from a `rails
    # console`. The `:logger` patch stays off: it copies every Rails log line, and
    # the request line carries the client IP, the user id and the request params.
    # The SQL subscriber stays off too: traces already carry every statement.
    config.rails.structured_logging.enabled = !running_console
    config.rails.structured_logging.subscribers = {
      action_controller: Sentry::Rails::LogSubscribers::ActionControllerSubscriber
    }
    config.before_send_log = ->(log) { scrub_log(log) }

    rate = Settings.sentry.traces_sample_rate.to_f
    config.traces_sampler = lambda do |context|
      path = context.dig(:env, "PATH_INFO") || context.dig(:env, :PATH_INFO)
      next false if path.to_s.start_with?(USAGE_INGEST_PATH)

      rate
    end

    # Was 1.0, which started and stopped a profiler on every single request. Most of
    # them were too short to yield anything: a production web log showed 67 profiles
    # started against 36 that logged "Not enough samples, discarding profiler" — more
    # than half the work thrown away at the end. Profile a slice instead, and only
    # inside traces that were sampled in the first place.
    config.profiles_sample_rate = 0.05

    # An active_support_logger breadcrumb carries the statement text of every query
    # and the URL of every redirect, query string included.
    config.before_breadcrumb = lambda do |breadcrumb, _hint|
      breadcrumb.data = without_user_input(breadcrumb.data) if breadcrumb.data.is_a?(Hash)
      breadcrumb
    end

    config.before_send_transaction = ->(event, _hint) { scrub_spans(scrub_transaction_name(scrub_request(event))) }
  end

  # A request the application log leaves out (the health check, every few seconds
  # per pod) is left out here too: the request log's message is "Controller#action".
  def scrub_log(log)
    return if Rails.application.config.lograge.ignore_actions.include?(log.body)

    log.attributes = without_user_input(log.attributes)
    log
  end

  def without_user_input(data)
    data.each_with_object({}) do |(key, value), kept|
      name = key.to_s
      next if USER_INPUT_KEYS.include?(name)
      next if CACHE_KEY_KEYS.include?(name) && Array(value).any? { |cache_key| cache_key.to_s.include?(RATE_LIMIT_KEY_PREFIX) }

      kept[key] =
        if value.is_a?(String) && URL_KEYS.include?(name) then scrub_url(value)
        elsif value.is_a?(String) && SQL_KEYS.include?(name) then mask_sql(value)
        else value
        end
    end
  end

  def mask_sql(sql)
    masked = sql.gsub(SQL_LITERAL, "?")
    masked.match?(SQL_UNSAFE_TO_MASK) ? sql[/\A\s*\K\w+/].to_s : masked
  end

  def scrub_url(url)
    url.split("?").first.to_s.gsub(TOKEN_PATH) { "/#{Regexp.last_match(1)}/[token]" }
  end

  # A database span's description is the statement text. The controller span
  # carries the request path in its data.
  def scrub_spans(event)
    event.spans.each do |span|
      span[:description] = mask_sql(span[:description].to_s) if span[:op].to_s.start_with?("db.sql")
      span[:data] = without_user_input(span[:data]) if span[:data].is_a?(Hash)
    end
    event
  end

  # A request no controller answers (middleware refused it, or raised) keeps the
  # raw path as its transaction name.
  def scrub_transaction_name(event)
    event.transaction = scrub_url(event.transaction) if event.transaction.to_s.start_with?("/")
    event
  end

  # Belt and braces over send_default_pii: whatever request data an event still
  # carries goes through the same parameter filter the Rails logs use.
  def scrub_request(event)
    request = event.request
    return event unless request

    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    request.data = filter.filter(request.data) if request.data.is_a?(Hash)
    request.url = scrub_url(request.url) if request.url.is_a?(String)
    request.cookies = {} if request.respond_to?(:cookies=)
    if request.headers.is_a?(Hash)
      request.headers = request.headers.reject { |name, _| SENSITIVE_HEADERS.any? { |h| h.casecmp?(name.to_s) } }
      request.headers = request.headers.to_h do |name, value|
        [ name, name.to_s.casecmp?("Referer") ? scrub_url(value.to_s) : value ]
      end
    end
    event
  end
end

Sentry.init { |config| SentryConfiguration.apply(config, dsn: Settings.sentry.rails_dsn) }

# sentry-rails leaves `register_error_subscriber` off, so a `Rails.error.report` reaches
# Sentry only from a source listed here. Turning the global subscriber on instead would
# also forward everything Rails itself reports through the executor.
forwarded_error_sources = {
  # One issue per runtime and caller, not one per credential.
  "agent_credential.refresh" => ->(context) {
    [ "agent_credential.refresh", context[:agent_type], context[:refresh_source] ]
  },
  # One issue per failure mode, not one per catalog row.
  "skills.catalog_backfill" => ->(context) { [ "skills.catalog_backfill", context[:error_class] ] },
  # One issue per failure mode, not one per MCP server.
  "mcp.tool_drift_scan" => ->(context) { [ "mcp.tool_drift_scan", context[:error_class] ] },
  # One issue per misspelled or removed flag, and per stale FEATURE_* variable.
  "feature_flags.unknown_flag" => ->(context) { [ "feature_flags.unknown_flag", context[:flag] ] },
  "feature_flags.undeclared_env" => ->(context) { [ "feature_flags.undeclared_env", context[:variable] ] }
}.freeze

Rails.error.subscribe(Class.new do
  define_method(:report) do |error, handled:, severity:, context:, source: nil|
    fingerprint = forwarded_error_sources[source]
    next if fingerprint.nil? || !Sentry.initialized?

    Sentry.with_scope do |scope|
      scope.set_tags(context.except(:credential_id, :failure_count).transform_values(&:to_s))
      scope.set_context("report", context)
      scope.set_fingerprint(fingerprint.call(context))
      scope.set_level(severity)
      Sentry.capture_exception(error)
    end
  end
end.new)

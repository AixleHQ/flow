# frozen_string_literal: true

require_relative "boot"

require "rails"
# The frameworks the app uses. rails/all also loaded Active Storage, Action
# Mailbox and Action Text — nothing uses them (uploads are Shrine) — and mounted
# their routes all the same.
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_mailer/railtie"
require "action_view/railtie"
require "action_cable/engine"
require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

require_relative "../lib/middleware/null_byte_guard"
require_relative "../lib/middleware/request_body_limit"

module Aixle
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    config.require_master_key = false
    config.secret_key_base = Settings.rails.secret_key_base
    config.public_file_server.enabled = true
    # A page that does not exist gets the app's own 404 page (ErrorsController).
    config.exceptions_app = ->(env) { ErrorsController.call(env) }

    config.middleware.insert_before 0, Middleware::NullByteGuard
    config.middleware.insert_after Middleware::NullByteGuard, Middleware::RequestBodyLimit
    config.middleware.use Rack::Attack

    # The runner gateway routes /runner/v1/* and /up only (config/routes.rb), so
    # Action Cable's own /cable mount stays out of it as well. The web process
    # keeps it, and draws the same mount itself in config/routes/web.rb.
    config.action_cable.mount_path = nil if ENV["AIXLE_PROCESS_MODE"] == "runner_gateway"

    # Drop the X-Runtime header — it exposes per-request server processing time
    # (a timing side-channel / fingerprinting aid) for no operational benefit (F4).
    config.middleware.delete Rack::Runtime

    config.lograge.enabled = true
    config.lograge.ignore_actions = [
      "Rails::HealthController#show"
      # "Api::V1::Internal::WsAuthController#show"
    ]
    config.lograge.custom_options = lambda do |event|
      return if event.name.include?("action_cable")

      # Read from the request itself, not from append_info_to_payload: the API
      # controllers (webhooks, MCP, the credential endpoints) never run that hook.
      # `ff` stays the raw chain, whose left end is the client's to write.
      request = event.payload[:request]
      options = { host: request.host, ip: RequestLog.client_ip(request), ff: request.get_header("HTTP_X_FORWARDED_FOR"),
                  user: event.payload[:user], session: event.payload[:session] }
      options[:impersonator] = event.payload[:impersonator] if event.payload[:impersonator]
      # MCP tool calls, the credential endpoints and the runner gateway post
      # secrets in bodies whose keys no parameter filter can predict (an op
      # result carries command output and file contents); their params are
      # never logged.
      return options.merge(event.payload.slice(:rpc, :tool).compact) if event.payload[:path].to_s.match?(%r{\A/(mcp|action_mcp|agents/credentials|agents/git/credentials|cloud/aws/credentials|azure/git/credentials|runner/v1)(/|\?|\z)})

      options.merge(params: event.payload[:params].except("controller", "action", "format", "utf8"))
    end

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets omniauth tasks runner_trusted_proxies.rb])

    config.generators do |g|
      g.template_engine :haml
      g.stylesheets false
      g.javascripts false
      g.helper false
      g.test_framework :test_unit, fixture: false
      g.factory_bot true
    end

    config.action_mailer.default_url_options = { host: Settings.domain, protocol: Settings.protocol }
    config.default_url_options = { host: Settings.domain, protocol: Settings.protocol }

    config.action_mailer.smtp_settings = {
      address: Settings.mailer.address,
      port: Settings.mailer.port,
      domain: Settings.mailer.domain,
      user_name: Settings.mailer.user_name,
      password: Settings.mailer.password,
      authentication: Settings.mailer.authentication,
      enable_starttls_auto: true
    }

    if ENV["RAILS_LOG_TO_STDOUT"].present?
      logger = ActiveSupport::Logger.new(STDOUT)
      logger.formatter = config.log_formatter
      config.logger = ActiveSupport::TaggedLogging.new(logger)
    end

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")
  end
end

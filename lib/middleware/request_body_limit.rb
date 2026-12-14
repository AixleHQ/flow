# frozen_string_literal: true

# Answers 413 to a request whose body is over its limit, before Rails sees it.
#
# Rails parses a JSON body into the parameters ahead of every controller callback
# (ActionController's instrumentation reads them), so before any authentication, and
# the parse takes far more memory than the body: about fifty times as much for a body
# of small objects. A limit inside a controller comes too late.
#
# A webhook endpoint has a limit of its own, whatever the body's type, declared in its
# controller. Any other body Rails would parse is held to JSON_BYTES, and MCP to
# MCP_JSON_BYTES: a page can be published inline as `html`, up to
# PageVersion::MAX_BYTES before it is escaped. Form bodies need nothing here: Rack
# refuses one over 4 MiB as it parses it.
#
# `CONTENT_LENGTH` is what is compared: Puma sets it for a chunked body too, to the
# length it decoded. A request that carries none is passed on.
module Middleware
  class RequestBodyLimit
    JSON_BYTES = 8 * 1024 * 1024
    MCP_JSON_BYTES = 64 * 1024 * 1024

    # The route's own path, then what the router also accepts after it: a trailing
    # slash, a format (`/webhooks/gitlab.json`), further segments.
    WEBHOOK = %r{\A/webhooks/(?<name>[a-z_]+)(?=[/.]|\z)}
    MCP = %r{\A/(?:mcp|action_mcp)(?=[/.]|\z)}

    def initialize(app)
      @app = app
    end

    def call(env)
      limit = limit_for(env)
      return too_large if limit && env["CONTENT_LENGTH"].to_i > limit

      @app.call(env)
    end

    private

    def limit_for(env)
      # The router squeezes repeated slashes before it matches, so `/webhooks//gitlab`
      # is the GitLab endpoint too.
      path = env["PATH_INFO"].to_s.squeeze("/")
      name = path[WEBHOOK, :name] if env["REQUEST_METHOD"] == "POST"
      limit = webhook_limits[name] if name
      return limit if limit
      return unless parsed_by_rails?(env)

      path.match?(MCP) ? MCP_JSON_BYTES : JSON_BYTES
    end

    # The media types of Rails' parameter parsers (JSON and its synonyms), looked up
    # as ActionDispatch::Request#content_mime_type does.
    def parsed_by_rails?(env)
      media = env["CONTENT_TYPE"].to_s[/\A[^,;]*/].strip.downcase
      type = Mime::LOOKUP[media]
      type ? ActionDispatch::Request.parameter_parsers.key?(type.symbol) : false
    end

    # Each limit lives in its controller. Looked up per request, not at boot:
    # the controllers are autoloaded, and reloaded in development.
    def webhook_limits
      {
        "github" => Webhooks::GithubController::MAX_PAYLOAD_BYTES,
        "gitlab" => Webhooks::GitlabController::MAX_PAYLOAD_BYTES,
        "stripe" => Webhooks::StripeController::MAX_PAYLOAD_BYTES,
        "azure_devops" => Webhooks::AzureDevopsController::MAX_PAYLOAD_BYTES,
        "trackers" => Webhooks::TrackersController::MAX_PAYLOAD_BYTES
      }
    end

    def too_large
      [ 413, { "content-type" => "text/plain" }, [ "Content Too Large" ] ]
    end
  end
end

# frozen_string_literal: true

# Answers 413 to a webhook delivery whose body is over its endpoint's limit,
# before Rails sees the request.
#
# A limit inside the controller comes too late: ActionController's own
# instrumentation reads the parameters, and so parses a JSON body, ahead of any
# callback. These endpoints authenticate from the body or after it (GitLab names
# the repository in it), so without this an unauthenticated sender chooses how
# much the app parses.
#
# `CONTENT_LENGTH` is what is compared: Puma sets it for a chunked body too, to
# the length it decoded. A request that carries none is passed on.
module Middleware
  class WebhookBodyLimit
    PREFIX = "/webhooks/"

    # The route's own path, then what the router also accepts after it: a
    # trailing slash, a format (`/webhooks/gitlab.json`), further segments.
    ENDPOINT = %r{\A/webhooks/(?<name>[a-z_]+)(?=[/.]|\z)}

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
      return unless env["REQUEST_METHOD"] == "POST"

      path = env["PATH_INFO"].to_s
      return unless path.start_with?(PREFIX)

      limits[path[ENDPOINT, :name]]
    end

    # Each limit lives in its controller. Looked up per request, not at boot:
    # the controllers are autoloaded, and reloaded in development.
    def limits
      {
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

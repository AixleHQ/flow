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
    # Longest prefix first where one contains another. The three at 512 KiB match
    # the MAX_PAYLOAD_BYTES their controllers already answer 413 above. GitLab's
    # hooks handled here (pipeline, merge request, note) run to tens of kilobytes;
    # a pipeline with hundreds of jobs stays well under its limit.
    LIMITS = {
      "/webhooks/gitlab" => 2 * 1024 * 1024,
      "/webhooks/stripe" => 512 * 1024,
      "/webhooks/azure_devops/" => 512 * 1024,
      "/webhooks/trackers/" => 512 * 1024
    }.freeze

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
      LIMITS.each { |prefix, limit| return limit if path == prefix || path.start_with?(prefix.end_with?("/") ? prefix : "#{prefix}/") }
      nil
    end

    def too_large
      [ 413, { "content-type" => "text/plain" }, [ "Content Too Large" ] ]
    end
  end
end

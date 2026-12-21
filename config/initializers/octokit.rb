# frozen_string_literal: true

# Every Octokit client copies these when it is built. Octokit sets no timeout of its
# own, and its middleware retries a read that timed out twice more: a GitHub that does
# not answer held a web request for minutes. The read timeout stays Net::HTTP's 60 s,
# so a job waits as long as it did for an answer. Connecting is cut from Net::HTTP's 60 s
# to 5 s for jobs too, as for every other provider client: a host that needs longer to
# accept a connection is not reachable in any useful sense. Http::Deadline::Middleware
# goes after the retry, so in a request each attempt is cut to the time the request has left.
Rails.application.config.to_prepare do
  Octokit.configure do |config|
    config.connection_options = Octokit::Default.connection_options.merge(request: { open_timeout: 5, timeout: 60 })
    config.middleware = Octokit::Default.middleware.dup.tap { |stack| stack.use Http::Deadline::Middleware }
  end
end

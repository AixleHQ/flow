# frozen_string_literal: true

module Http
  # How long one request, a page or an agent's tool call, may spend in all on calls to
  # providers (ProviderCallBudget and MCPController start the clock). Each call gets the
  # lesser of its own timeout and the time left; with no time left a call is not sent and
  # the client reports the timeout it reports for a provider that did not answer. A job
  # has no deadline.
  module Deadline
    # The call was never sent: the request had used up its time. A Faraday::TimeoutError,
    # so a client that does not know this class reports it as a timeout.
    class Expired < Faraday::TimeoutError
      def initialize(message = "This request ran out of time for calls to the provider") = super
    end

    module_function

    def web_limit = (Settings.provider_calls&.web_limit || 30).to_f
    def mcp_limit = (Settings.provider_calls&.mcp_limit || 90).to_f
    def connect_limit = (Settings.provider_calls&.connect_limit || 90).to_f

    def start!(seconds = web_limit)
      Current.provider_deadline = now + seconds
    end

    # Seconds left, or nil when nothing limits the current work.
    def left
      deadline = Current.provider_deadline
      deadline && [ deadline - now, 0.0 ].max
    end

    # A write is not started with less time than this left (or its own timeout, when that
    # is shorter): cut shorter, one that would have landed times out with an outcome nobody
    # knows, and the caller may send it twice.
    WRITE_FLOOR = 10.0

    # The timeout a call may use: its own (nil for none), cut to the time left.
    def timeout(own, write: false)
      remaining = left
      return own if remaining.nil?
      raise Expired if remaining <= 0
      raise Expired if write && remaining < [ own&.to_f || WRITE_FLOOR, WRITE_FLOOR ].min

      own ? [ own.to_f, remaining ].min : remaining
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # Applies the deadline to every request of a Faraday connection, Octokit's included.
    # It sits after any retry middleware, so each attempt is cut to the time left.
    #
    # `whole: true` is for OAuth token requests: a refresh rotates the refresh token, and a
    # code is spent on first use, so one cut short after the provider acted loses the
    # credential. Such a request is sent with its own timeout or not at all.
    class Middleware < Faraday::Middleware
      READS = %i[get head options].freeze

      def on_request(env)
        return if Current.provider_deadline.nil?

        request = env.request
        if options[:whole]
          raise Expired if Deadline.left < [ request.timeout, request.open_timeout ].compact.sum
        else
          write = READS.exclude?(env.method)
          request.timeout = Deadline.timeout(request.timeout, write: write)
          request.open_timeout = Deadline.timeout(request.open_timeout, write: write)
        end
      end
    end
  end
end

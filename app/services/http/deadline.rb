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

    # How long the cleanup of a removed connection may take (#for_cleanup).
    CLEANUP_LIMIT = 600.0

    # Gives the block its own, long limit in place of the request's. For deleting what a
    # removed connection left at its provider: Flow keeps no credential to try again with,
    # so a call dropped for lack of time would leave a webhook or a live token for good.
    # A job has no deadline and gets none here.
    def for_cleanup(&)
      return yield if Current.provider_deadline.nil?

      Current.set(provider_deadline: now + CLEANUP_LIMIT, &)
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
    # `whole: true` is for OAuth connections: a token request rotates the refresh token or
    # spends a single-use code, so one cut short after the provider acted loses the
    # credential. Such a write keeps its own timeout while any time is left, and may run
    # past the deadline by up to that timeout; the connection's reads are cut as usual.
    #
    # A client marks a call it knows is a read although it is sent as a POST (a GraphQL
    # query) with `request.options.context = { read: true }`; it gets no write floor.
    #
    # A retry middleware before this one sends the same env again. A write it already sent
    # once may have landed, so running out of time on its retry is a plain timeout, which
    # the clients report as an unknown outcome, not Expired.
    class Middleware < Faraday::Middleware
      READS = %i[get head options].freeze

      def on_request(env)
        return if Current.provider_deadline.nil?

        request = env.request
        write = READS.exclude?(env.method) && !request.context&.dig(:read)
        sent_before = env[:deadline_sent]
        if options[:whole] && write
          raise Expired if Deadline.left <= 0
        else
          request.timeout = Deadline.timeout(request.timeout, write: write)
          request.open_timeout = Deadline.timeout(request.open_timeout, write: write)
        end
        env[:deadline_sent] = true
      rescue Expired
        raise if !write || !sent_before

        raise Faraday::TimeoutError, "The request ran out of time to retry a write that may have landed"
      end
    end
  end
end

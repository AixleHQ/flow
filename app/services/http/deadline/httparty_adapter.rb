# frozen_string_literal: true

module Http
  module Deadline
    # Http::Deadline for HTTParty (the gitlab gem): HTTParty builds a Net::HTTP for each
    # request through its connection adapter, so each one is cut to the time left. With
    # none left the call is not sent and fails as one that could not connect. The adapter
    # is not told the request's method, so every call keeps a write's floor.
    class HttpartyAdapter < HTTParty::ConnectionAdapter
      def connection
        http = super
        return http if Current.provider_deadline.nil?

        http.open_timeout = Deadline.timeout(http.open_timeout, write: true)
        http.read_timeout = Deadline.timeout(http.read_timeout, write: true)
        http.write_timeout = Deadline.timeout(http.write_timeout, write: true)
        http
      rescue Expired => e
        raise Net::OpenTimeout, e.message
      end
    end
  end
end

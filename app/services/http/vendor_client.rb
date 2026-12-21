# frozen_string_literal: true

module Http
  # What every vendor REST or GraphQL client does the same way: which answers are
  # retried and how long it waits between tries (through Http::RetryWait), which
  # transport failures may have landed, the deadline of a web request (Http::Deadline)
  # and one log line per call. A subclass sends the call and turns a final answer into
  # its own error; it holds no retry or status policy of its own.
  #
  # Only a read is retried. A write that timed out or met a server error may have
  # landed, so it raises the subclass's `outcome_unknown` instead.
  class VendorClient
    MAX_RETRIES = 2
    # Raised by the transport after the request may have left.
    TRANSPORT_ERRORS = [ Faraday::TimeoutError, Faraday::ConnectionFailed ].freeze

    # The fields of an answer this class reads, for a client whose transport is not Faraday.
    # `headers` takes lowercase names.
    Response = Data.define(:status, :headers, :body) do
      def success? = status.between?(200, 299)
    end

    # A Faraday connection to `url` with the given timeouts, the web request's deadline
    # and no redirect middleware: a followed redirect would resend the credential to
    # whatever host the provider named.
    def self.connection(url: nil, open_timeout:, timeout:)
      Faraday.new(url: url) do |f|
        f.options.open_timeout = open_timeout
        f.options.timeout = timeout
        yield f if block_given?
        f.use Deadline::Middleware
        f.adapter Faraday.default_adapter
      end
    end

    def initialize(retry_delay: 0.3, sleeper: Kernel.method(:sleep), logger: Rails.logger)
      @retry_delay = retry_delay
      @sleeper = sleeper
      @logger = logger
    end

    private

    # Sends a call until it has a final answer, and returns that answer when it is a
    # success. The block sends the call once and returns the response. `label` names the
    # call in the log; it must carry no query string, which can hold issue text.
    def call(label, write:)
      attempt = 0
      reauthorized = false
      loop do
        response = send_once(label, write) { yield }
        case classify(response)
        when :ok then return response
        when :unauthorized
          raise error_for(response) if reauthorized || !reauthorize

          reauthorized = true
        when :throttled
          raise error_for(response) unless !write && attempt < MAX_RETRIES && wait(throttle_wait(retry_after(response)))

          attempt += 1
        when :server_error
          raise outcome_unknown("#{vendor} returned #{response.status} on a write") if write
          unless retry_server_error?(response) && attempt < MAX_RETRIES &&
                 wait((@retry_delay * (2**attempt)) + rand(0.0..(@retry_delay / 2)))
            raise error_for(response)
          end

          attempt += 1
        else raise error_for(response)
        end
      end
    end

    def send_once(label, write)
      started = Deadline.now
      response = yield
      log(label, response, started)
      response
    rescue Deadline::Expired
      raise timeout_error("#{vendor} did not answer in time: this request ran out of time for calls to it")
    rescue *unsent_errors => e
      raise timeout_error("#{vendor} could not be reached (#{e.class.name.demodulize})")
    rescue *transport_errors => e
      raise outcome_unknown("#{vendor} did not answer (#{e.class.name.demodulize})") if write

      raise timeout_error("#{vendor} did not answer (#{e.class.name.demodulize})")
    end

    def wait(seconds) = !seconds.nil? && RetryWait.wait(seconds, sleeper: @sleeper)

    # What the answer means for the retry policy: :ok (returned), :unauthorized (retried
    # once after #reauthorize), :throttled, :server_error (reads retried), or :failed.
    def classify(response)
      case response.status
      when 200..299 then :ok
      when 401 then :unauthorized
      when 429 then :throttled
      when 500..599 then :server_error
      else :failed
      end
    end

    def retry_after(response) = response.headers["retry-after"].to_f

    # Seconds to wait before retrying a throttled read, or nil to give up. The provider's
    # Retry-After, kept between half a second and 30 seconds.
    def throttle_wait(retry_after) = retry_after.clamp(0.5, 30)

    # Whether a read that met this 5xx is worth sending again.
    def retry_server_error?(_response) = true

    # Gets a fresh credential after a 401; true when there is one to retry with.
    def reauthorize = false

    def transport_errors = TRANSPORT_ERRORS

    # Raised by the transport before the request could leave, so even a write is only a timeout.
    def unsent_errors = []

    # One line per call: the vendor's request id, never a header or a body.
    def log(label, response, started)
      ms = ((Deadline.now - started) * 1000).round
      request_id = response.headers[request_id_header] if request_id_header
      @logger.info("[#{self.class.name}] #{label} status=#{response.status} ms=#{ms}#{" request_id=#{request_id}" if request_id}" \
                   "#{log_details(response)}")
    end

    # Extra `key=value` fields for the log line, led by a space: what an operator reads to see
    # how close a connection is to the provider's limit.
    def log_details(_response) = nil

    def request_id_header = nil

    # The name people know the provider by, in messages.
    def vendor = raise(NotImplementedError)

    # The error a final answer that is not a success raises.
    def error_for(_response) = raise(NotImplementedError)

    def timeout_error(_message) = raise(NotImplementedError)

    def outcome_unknown(_message) = raise(NotImplementedError)
  end
end

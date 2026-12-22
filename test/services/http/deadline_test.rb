# frozen_string_literal: true

require "test_helper"

module Http
  class DeadlineTest < ActiveSupport::TestCase
    def connection(whole: false, timeout: 30, retries: false)
      Faraday.new("https://provider.example.com", request: { timeout: timeout, open_timeout: 5 }) do |f|
        f.request :retry, max: 1, interval: 0, methods: %i[get put], exceptions: [ Faraday::TimeoutError ] if retries
        f.use Deadline::Middleware, whole: whole
        f.adapter :test do |stub|
          yield stub if block_given?
          stub.get("/read") { |env| [ 200, {}, env.request.timeout.to_s ] }
          stub.post("/write") { |env| [ 200, {}, env.request.timeout.to_s ] }
        end
      end
    end

    test "a call keeps its own timeout, or the time left when that is shorter" do
      Deadline.start!(20)
      assert_in_delta 20, connection.get("/read").body.to_f, 0.5

      Deadline.start!(100)
      assert_equal 30, connection.get("/read").body.to_f
    end

    test "nothing limits work that has no deadline" do
      assert_equal 30, connection.get("/read").body.to_f
    end

    test "a call is not sent once the time is up" do
      Deadline.start!(-1)

      assert_raises(Deadline::Expired) { connection.get("/read") }
    end

    test "a write is not started below the floor, while a read still goes" do
      Deadline.start!(Deadline::WRITE_FLOOR - 1)

      assert_raises(Deadline::Expired) { connection.post("/write") }
      assert connection.get("/read").success?

      Deadline.start!(Deadline::WRITE_FLOOR + 1)
      assert connection.post("/write").success?
    end

    test "a call marked as a read is a read even when sent as a POST" do
      Deadline.start!(Deadline::WRITE_FLOOR - 1)

      assert connection.post("/write") { |req| req.options.context = { read: true } }.success?
    end

    test "a whole write keeps its own timeout while any time is left, and a read on it is cut" do
      Deadline.start!(2)

      assert_equal 30, connection(whole: true).post("/write").body.to_f
      assert_in_delta 2, connection(whole: true).get("/read").body.to_f, 0.5

      Deadline.start!(-1)
      assert_raises(Deadline::Expired) { connection(whole: true).post("/write") }
    end

    test "a write retried after it was sent is a plain timeout, not a call that never left" do
      attempts = 0
      client = connection(retries: true) do |stub|
        stub.put("/write") do
          attempts += 1
          Deadline.start!(-1)
          raise Faraday::TimeoutError
        end
      end
      Deadline.start!(60)

      error = assert_raises(Faraday::TimeoutError) { client.put("/write") }

      assert_not_kind_of Deadline::Expired, error
      assert_equal 1, attempts
    end

    test "a write refused before it was ever sent stays Expired through a retry" do
      Deadline.start!(Deadline::WRITE_FLOOR - 1)

      assert_raises(Deadline::Expired) { connection(retries: true).put("/write") }
    end

    test "a cleanup gets its own limit and the request's comes back after it" do
      Deadline.start!(1)
      Deadline.for_cleanup { assert_equal 30, connection.post("/write").body.to_f }
      assert_raises(Deadline::Expired) { connection.post("/write") }

      Current.provider_deadline = nil
      Deadline.for_cleanup { assert_nil Deadline.left }
    end

    test "a waiting budget is spent once and refuses a wait past the deadline" do
      Current.retry_wait_left = 5
      Deadline.start!(30)

      assert RetryWait.wait(3, sleeper: ->(_) { })
      assert_not RetryWait.wait(3, sleeper: ->(_) { })

      Current.retry_wait_left = 5
      Deadline.start!(2)
      assert_not RetryWait.wait(3, sleeper: ->(_) { })
    end
  end
end

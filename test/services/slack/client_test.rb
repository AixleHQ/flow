# frozen_string_literal: true

require "test_helper"

module Slack
  class ClientTest < ActiveSupport::TestCase
    include RawHttpServer

    test "exchange_code returns the parsed body when Slack responds ok" do
      stub_request(:post, "https://slack.com/api/oauth.v2.access")
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: { ok: true, access_token: "xoxb-1", bot_user_id: "U1", team: { id: "T1", name: "Acme" } }.to_json
        )

      res = Slack::Client.exchange_code(code: "c", redirect_uri: "https://x/cb")

      assert_equal "xoxb-1", res["access_token"]
      assert_equal "T1", res.dig("team", "id")
    end

    test "exchange_code raises Slack::Client::Error when Slack responds ok:false" do
      stub_request(:post, "https://slack.com/api/oauth.v2.access")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { ok: false, error: "invalid_code" }.to_json)

      error = assert_raises(Slack::Client::Error) do
        Slack::Client.exchange_code(code: "c", redirect_uri: "https://x/cb")
      end
      assert_match(/invalid_code/, error.message)
    end

    test "download_file returns the file body with the bearer token" do
      stub_request(:get, "https://files.slack.com/ok")
        .with(headers: { "Authorization" => "Bearer xoxb-1" })
        .to_return(status: 200, body: "hello")

      assert_equal "hello", Slack::Client.download_file(url: "https://files.slack.com/ok", token: "xoxb-1")
    end

    test "download_file aborts when the body exceeds max_bytes" do
      stub_request(:get, "https://files.slack.com/big").to_return(status: 200, body: "x" * 100)

      assert_raises(Slack::Client::Error) do
        Slack::Client.download_file(url: "https://files.slack.com/big", token: "xoxb-1", max_bytes: 10)
      end
    end

    test "upload_files runs the external-upload flow and shares files in one message" do
      get_url = stub_request(:post, "https://slack.com/api/files.getUploadURLExternal")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { ok: true, upload_url: "https://files.slack.com/upload/x", file_id: "F1" }.to_json)
      put_bytes = stub_request(:post, "https://files.slack.com/upload/x").to_return(status: 200, body: "OK")
      complete = stub_request(:post, "https://slack.com/api/files.completeUploadExternal")
        .with(body: hash_including("channel_id" => "C1", "thread_ts" => "5.5", "initial_comment" => "hi"))
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { ok: true }.to_json)

      res = Slack::Client.upload_files(token: "xoxb-1", channel: "C1",
        files: [ { filename: "a.rb", content: "puts 1" } ], initial_comment: "hi", thread_ts: "5.5")

      assert res["ok"]
      assert_requested get_url
      assert_requested put_bytes
      assert_requested complete
    end

    test "upload_files uploads binary file bytes without an encoding error" do
      binary = "\x89PNG\r\n\x1a\n\x00\xFF\xFEbytes".b
      get_url = stub_request(:post, "https://slack.com/api/files.getUploadURLExternal")
        .with(body: hash_including("filename" => "chart.png", "length" => binary.bytesize.to_s))
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { ok: true, upload_url: "https://files.slack.com/upload/b", file_id: "F2" }.to_json)
      put_bytes = stub_request(:post, "https://files.slack.com/upload/b")
        .with { |req| req.body.b.include?(binary) }
        .to_return(status: 200, body: "OK")
      complete = stub_request(:post, "https://slack.com/api/files.completeUploadExternal")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { ok: true }.to_json)

      res = Slack::Client.upload_files(token: "xoxb-1", channel: "C1",
        files: [ { filename: "chart.png", content: binary } ])

      assert res["ok"]
      assert_requested get_url
      assert_requested put_bytes
      assert_requested complete
    end

    test "a call Slack never answers raises Unreachable, a Slack::Client::Error the callers already handle" do
      calls = {
        "oauth.v2.access" => -> { Slack::Client.exchange_code(code: "c", redirect_uri: "https://x/cb") },
        "auth.test" => -> { Slack::Client.auth_test(token: "xoxb-1") },
        "chat.postMessage" => -> { Slack::Client.post_message(token: "xoxb-1", channel: "C1", text: "hi") },
        "views.open" => -> { Slack::Client.open_view(token: "xoxb-1", trigger_id: "t", view: {}) }
      }

      [ :to_timeout, [ :to_raise, Errno::ECONNREFUSED ] ].each do |failure|
        calls.each do |method, call|
          stub = stub_request(:post, "https://slack.com/api/#{method}").public_send(*failure)

          error = assert_raises(Slack::Client::Unreachable, "#{method} #{failure}") { call.call }

          assert_kind_of Slack::Client::Error, error
          assert_requested stub
          WebMock.reset!
        end
      end
    end

    test "a send that timed out is not sent again" do
      stub = stub_request(:post, "https://slack.com/api/chat.postMessage").to_timeout

      assert_raises(Slack::Client::Unreachable) { Slack::Client.post_message(token: "xoxb-1", channel: "C1", text: "hi") }

      assert_requested stub, times: 1
    end

    test "every call has a connect and a read timeout, and views.open a shorter one" do
      default = Slack::Client.send(:connection).options
      view = Slack::Client.send(:connection, open_timeout: Slack::Client::VIEW_TIMEOUT, timeout: Slack::Client::VIEW_TIMEOUT).options

      assert_equal [ 5, 15 ], [ default.open_timeout, default.timeout ]
      assert_equal [ 2, 2 ], [ view.open_timeout, view.timeout ]
    end

    test "download_file tries a download that stalled again and returns the whole body" do
      stub = stub_request(:get, "https://files.slack.com/slow").to_raise(Net::ReadTimeout).then.to_return(status: 200, body: "hello")

      assert_equal "hello", Slack::Client.download_file(url: "https://files.slack.com/slow", token: "xoxb-1", max_bytes: 100)
      assert_requested stub, times: 2
    end

    test "download_file raises Unreachable once its tries are used up" do
      stub = stub_request(:get, "https://files.slack.com/gone").to_raise(Net::ReadTimeout)

      assert_raises(Slack::Client::Unreachable) do
        Slack::Client.download_file(url: "https://files.slack.com/gone", token: "xoxb-1", max_bytes: 100)
      end
      assert_requested stub, times: 3
    end

    test "download_file starts over when the connection is cut mid-file" do
      with_raw_http_server(RawHttpServer::CUT_SHORT, RawHttpServer::WHOLE) do |port, requests|
        body = Slack::Client.download_file(url: "http://127.0.0.1:#{port}/f", token: "xoxb-1", max_bytes: 1000)

        assert_equal "x" * 100, body
        assert_equal 2, requests.size
      end
    end

    test "download_file starts over when a TLS connection is cut mid-file" do
      with_raw_http_server(RawHttpServer::CUT_SHORT, RawHttpServer::WHOLE, tls: true) do |port, requests|
        body = Slack::Client.download_file(url: "https://127.0.0.1:#{port}/f", token: "xoxb-1", max_bytes: 1000)

        assert_equal "x" * 100, body
        assert_equal 2, requests.size
      end
    end

    test "download_file never returns part of a file as the file" do
      with_raw_http_server(RawHttpServer::CUT_SHORT) do |port, requests|
        assert_raises(Slack::Client::Unreachable) do
          Slack::Client.download_file(url: "http://127.0.0.1:#{port}/f", token: "xoxb-1", max_bytes: 1000)
        end
        assert_equal 3, requests.size
      end
    end

    test "upload_files raises Unreachable when the byte upload times out" do
      stub_request(:post, "https://slack.com/api/files.getUploadURLExternal")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { ok: true, upload_url: "https://files.slack.com/upload/t", file_id: "F3" }.to_json)
      put_bytes = stub_request(:post, "https://files.slack.com/upload/t").to_timeout

      assert_raises(Slack::Client::Unreachable) do
        Slack::Client.upload_files(token: "xoxb-1", channel: "C1", files: [ { filename: "a.rb", content: "puts 1" } ])
      end
      assert_requested put_bytes, times: 1
    end
  end
end

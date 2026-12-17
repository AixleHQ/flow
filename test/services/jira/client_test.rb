# frozen_string_literal: true

require "test_helper"

class Jira::ClientTest < ActiveSupport::TestCase
  class RecordingCredential
    attr_reader :invalidations

    def initialize(tokens)
      @tokens = tokens
      @invalidations = 0
    end

    def authorization_headers = { "Authorization" => "Bearer #{@tokens.first}" }

    def invalidate!
      @invalidations += 1
      @tokens.shift
    end
  end

  def client(tokens = [ "t1" ])
    @credential = RecordingCredential.new(tokens)
    Jira::Client.new(cloud_id: "cloud-1", credential: @credential, retry_delay: 0)
  end

  test "each path segment is encoded on its own under the site's gateway path" do
    stub_request(:get, "#{jira_url('cloud-1', 'api', '2', 'issue', 'ENG-1%2F..%3Fx')}?fields=summary")
      .with(headers: { "Authorization" => "Bearer t1" }).to_return(status: 200, body: { id: "1" }.to_json)

    assert_equal({ "id" => "1" }, client.get("api", "2", "issue", "ENG-1/..?x", params: { fields: "summary" }))
  end

  test "a refused token is renewed once and the request repeated" do
    stub_request(:get, jira_url("cloud-1", "api", "2", "myself")).with(headers: { "Authorization" => "Bearer t1" }).to_return(status: 401)
    stub_request(:get, jira_url("cloud-1", "api", "2", "myself")).with(headers: { "Authorization" => "Bearer t2" })
                                                                   .to_return(status: 200, body: { accountId: "a" }.to_json)

    assert_equal "a", client(%w[t1 t2]).get("api", "2", "myself")["accountId"]
    assert_equal 1, @credential.invalidations
  end

  test "Jira's error envelope becomes the message, with the code callers branch on" do
    stub_request(:post, jira_url("cloud-1", "api", "2", "issue"))
      .to_return(status: 400, body: { errorMessages: [], errors: { summary: "You must specify a summary of the issue." } }.to_json)
    stub_request(:get, jira_url("cloud-1", "api", "2", "issue", "ENG-9")).to_return(status: 404, body: { errorMessages: [ "Issue does not exist" ] }.to_json)

    error = assert_raises(Jira::Error) { client.post("api", "2", "issue", body: { fields: {} }) }
    assert_equal [ "validation_failed", "summary: You must specify a summary of the issue." ], [ error.code, error.message ]
    assert_equal({ "summary" => "You must specify a summary of the issue." }, error.details)
    assert_equal "not_found", assert_raises(Jira::Error) { client.get("api", "2", "issue", "ENG-9") }.code
  end

  test "a throttled read is retried after Retry-After; a throttled write is not" do
    stub_request(:get, jira_url("cloud-1", "api", "2", "myself"))
      .to_return({ status: 429, headers: { "Retry-After" => "0" } }, { status: 200, body: "{}" })
    stub_request(:post, jira_url("cloud-1", "api", "2", "issue")).to_return(status: 429, headers: { "Retry-After" => "0" })

    assert_equal({}, client.get("api", "2", "myself"))
    assert_equal "rate_limited", assert_raises(Jira::Error) { client.post("api", "2", "issue", body: {}) }.code
  end

  test "a throttled read waits only while the web request has budget for it" do
    throttled = { status: 429, headers: { "Retry-After" => "4" } }
    stub_request(:get, jira_url("cloud-1", "api", "2", "myself")).to_return(throttled)
    slept = []
    client = Jira::Client.new(cloud_id: "cloud-1", credential: RecordingCredential.new([ "t1" ]), retry_delay: 0,
                              sleeper: ->(seconds) { slept << seconds })

    Current.retry_wait_left = 3.0
    error = assert_raises(Jira::Error) { client.get("api", "2", "myself") }
    assert_equal "rate_limited", error.code
    assert_empty slept

    stub_request(:get, jira_url("cloud-1", "api", "2", "myself")).to_return(throttled, { status: 200, body: "{}" })
    Current.retry_wait_left = 5.0
    assert_equal({}, client.get("api", "2", "myself"))
    assert_equal [ 4.0 ], slept
  end

  test "a server error is not retried once the web request has no budget" do
    stub_request(:get, jira_url("cloud-1", "api", "2", "myself")).to_return(status: 503)
    Current.retry_wait_left = 0.0
    client = Jira::Client.new(cloud_id: "cloud-1", credential: RecordingCredential.new([ "t1" ]), retry_delay: 0.3)

    assert_equal "provider_error", assert_raises(Jira::Error) { client.get("api", "2", "myself") }.code
    assert_requested :get, jira_url("cloud-1", "api", "2", "myself"), times: 1
  end

  test "a write that met a server error or a timeout may have landed" do
    stub_request(:post, jira_url("cloud-1", "api", "2", "issue", "1", "comment")).to_return(status: 502)
    stub_request(:put, jira_url("cloud-1", "api", "2", "issue", "1")).to_timeout
    stub_request(:get, jira_url("cloud-1", "api", "2", "issue", "1")).to_return({ status: 503 }, { status: 200, body: "{}" })

    assert_raises(Jira::Error::OutcomeUnknown) { client.post("api", "2", "issue", "1", "comment", body: { body: "x" }) }
    assert_raises(Jira::Error::OutcomeUnknown) { client.put("api", "2", "issue", "1", body: {}) }
    assert_equal({}, client.get("api", "2", "issue", "1"))
  end

  test "a write the web request had no time left for was never sent, so it is a timeout" do
    comment = stub_request(:post, jira_url("cloud-1", "api", "2", "issue", "1", "comment")).to_return(status: 201, body: "{}")
    Current.provider_deadline = Http::Deadline.now - 1

    error = assert_raises(Jira::Error) { client.post("api", "2", "issue", "1", "comment", body: { body: "x" }) }

    assert_equal "timeout", error.code
    assert_equal "Jira did not answer in time: this request ran out of time for calls to it", error.message
    assert_not_requested comment
  end

  test "a write is not started with too little of the request's time left to finish, a read still is" do
    comment = stub_request(:post, jira_url("cloud-1", "api", "2", "issue", "1", "comment")).to_return(status: 201, body: "{}")
    issue = stub_request(:get, jira_url("cloud-1", "api", "2", "issue", "1")).to_return(status: 200, body: "{}")
    Current.provider_deadline = Http::Deadline.now + (Http::Deadline::WRITE_FLOOR / 2)

    assert_equal "timeout", assert_raises(Jira::Error) { client.post("api", "2", "issue", "1", "comment", body: { body: "x" }) }.code
    assert_equal({}, client.get("api", "2", "issue", "1"))
    assert_not_requested comment
    assert_requested issue
  end
end

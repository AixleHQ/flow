# frozen_string_literal: true

require "test_helper"

# Insights::Relay and Insights::OtlpEnvelope (docs/design/insights-otlp-relay.md §4–§5):
# what an exported session's agent sends reaches the outbox enriched and masked, and the
# outbox reaches Insights, tried again while Insights fails to take it.
class Insights::RelayTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :running, user: @user, project: @project, agent_type: "claude_code")
    @integration = connect_to_insights!(@project, insights_project_id: "ip-7")
    @insights = FakeInsightsClient.new
  end

  test "a proven session's logs are kept as the agent wrote them, with Flow's identity and the session key removed" do
    Insights::Relay.capture(logs_payload(@session, extra_resource: { "user.email" => "agent@forged.test" }), [ @session ])

    batch = InsightsOtlpBatch.sole
    assert_equal [ "logs", 1, @integration, @project ], [ batch.signal, batch.record_count, batch.integration, batch.project ]
    resource = batch.request.dig("resourceLogs", 0)
    attrs = attributes(resource.dig("resource", "attributes"))
    assert_equal @user.email, attrs["user.email"]
    assert_equal "ip-7", attrs["insights.project.id"]
    assert_equal "aixle-flow", attrs["service.name"]
    assert_equal "claude-code", attrs["aixle_flow.agent.service.name"]
    session_id = resource.dig("resource", "attributes").find { |kv| kv["key"] == "aixle_flow.session.id" }
    assert_equal({ "stringValue" => @session.id.to_s }, session_id["value"])
    assert_not attrs.key?("terminal_session_token")
    assert_not attrs.key?(UsageStatistics::SessionKey::ATTRIBUTE)

    record = resource.dig("scopeLogs", 0, "logRecords", 0)
    record_attrs = attributes(record["attributes"])
    assert_equal "user_prompt", record_attrs["event.name"]
    assert_equal "deploy it", record_attrs["prompt"]
    assert_match(/\A\h{32}\z/, record_attrs["aixle_flow.record.id"])
  end

  test "each resource of an agent's request is a batch of its own" do
    payload = logs_payload(@session)
    payload["resourceLogs"] << logs_payload(@session, extra_resource: { "service.version" => "2" })["resourceLogs"].first

    Insights::Relay.capture(payload, [ @session ])

    assert_equal [ 1, 1 ], InsightsOtlpBatch.order(:id).map { |batch| batch.request["resourceLogs"].size }
  end

  test "the same record gets the same id, so a re-send can be told apart from a new one" do
    2.times { Insights::Relay.capture(logs_payload(@session), [ @session ]) }

    ids = InsightsOtlpBatch.order(:id).map do |batch|
      attributes(batch.request.dig("resourceLogs", 0, "scopeLogs", 0, "logRecords", 0, "attributes"))["aixle_flow.record.id"]
    end
    assert_equal 1, ids.uniq.size
  end

  test "the session's own secrets are masked wherever they appear" do
    secret = create(:config_item, :secret, scope: @project, name: "DEPLOY_TOKEN", value: "tok_live_9f8e7d6c5b4a")
    @session.config_items << secret

    Insights::Relay.capture(logs_payload(@session.reload, prompt: "use tok_live_9f8e7d6c5b4a to deploy"), [ @session ])

    assert_not_includes Zlib.gunzip(InsightsOtlpBatch.sole.payload), "tok_live_9f8e7d6c5b4a"
  end

  test "metrics whose data points carry the session key are claimed by that session" do
    payload = { "resourceMetrics" => [ { "resource" => { "attributes" => [] }, "scopeMetrics" => [ { "metrics" => [
      { "name" => "kiro.credits", "sum" => { "dataPoints" => [ { "asDouble" => 0.4, "attributes" => session_attributes(@session) } ] } }
    ] } ] } ] }

    Insights::Relay.capture(payload, [ @session ])

    batch = InsightsOtlpBatch.sole
    assert_equal [ "metrics", 1 ], [ batch.signal, batch.record_count ]
    point = batch.request.dig("resourceMetrics", 0, "scopeMetrics", 0, "metrics", 0, "sum", "dataPoints", 0)
    assert_empty point["attributes"]
  end

  test "nothing is kept for a project that is not exported, or for a resource that proves no session" do
    other = create(:terminal_session, :running, user: @user, project: create(:project, company: @company, owner: @user))
    unproven = logs_payload(@session)
    unproven["resourceLogs"][0]["resource"]["attributes"].reject! { |kv| kv["key"] == UsageStatistics::SessionKey::ATTRIBUTE }

    Insights::Relay.capture(logs_payload(other), [ other ])
    Insights::Relay.capture(unproven, [ @session ])

    assert_equal 0, InsightsOtlpBatch.count
  end

  test "a broken batch never fails the ingest" do
    assert_nil Insights::Relay.capture({ "resourceLogs" => "garbage" }, [ @session ])
  end

  test "a session's proxy log goes out as one record per entry that kept its body, in rows of at most MAX_RECORDS" do
    log = Array.new(Insights::LogRecords::MAX_RECORDS + 1) { |index| proxy_entry(body: %({"usage":{"n":#{index}}})) } +
          [ proxy_entry(body: "<omitted: not logged>"), proxy_entry(body: ""), "not json" ]

    Insights::Relay.capture_logs(@session, { "logs/http.log" => "#{log.join("\n")}\n" }, adapter_for(@session))

    rows = InsightsOtlpBatch.order(:id).to_a
    assert_equal [ Insights::LogRecords::MAX_RECORDS, 1 ], rows.map(&:record_count)
    record = rows.first.request.dig("resourceLogs", 0, "scopeLogs", 0, "logRecords", 0)
    assert_equal({ "event.name" => "aixle_flow.http_log", "aixle_flow.log.name" => "http.log" },
                 attributes(record["attributes"]).except("aixle_flow.record.id"))
    assert_match(/\A\h{32}\z/, attributes(record["attributes"])["aixle_flow.record.id"])
  end

  test "the transcripts an adapter names go out whole, timed by their own entries, and its other logs stay out" do
    kiro = create(:terminal_session, :running, user: @user, project: @project, agent_type: "kiro_cli")
    transcript = [ { timestamp: "2026-12-06T09:00:01Z", payload: { type: "prompt", content: "deploy it" } },
                   { timestamp: "2026-12-06T09:00:09Z",
                     payload: { type: "session_metadata", key: "creditSplit", value: { main: 0.42 } } } ].map(&:to_json)
    logs = { "logs/sess_ab12.messages.jsonl" => "#{transcript.join("\n")}\n",
             "logs/sess_ab12.sub-77.jsonl" => "#{transcript.first}\n",
             "logs/20261206T0900-kiro.log" => %({"level":"error"}\n),
             "logs/context.log" => "injected context\n" }

    Insights::Relay.capture_logs(kiro, logs, adapter_for(kiro))

    records = InsightsOtlpBatch.order(:id).flat_map { |row| row.request.dig("resourceLogs", 0, "scopeLogs", 0, "logRecords") }
    assert_equal transcript + [ transcript.first ], records.map { |record| record.dig("body", "stringValue") }
    assert_equal [ "aixle_flow.transcript" ] * 3, records.map { |record| attributes(record["attributes"])["event.name"] }
    assert_equal %w[sess_ab12.messages.jsonl sess_ab12.messages.jsonl sess_ab12.sub-77.jsonl],
                 records.map { |record| attributes(record["attributes"])["aixle_flow.log.name"] }
    assert_equal "1796547601000000000", records.first["timeUnixNano"]
  end

  test "an Antigravity conversation transcript goes out, a Claude Code transcript does not" do
    agy = create(:terminal_session, :running, user: @user, project: @project, agent_type: "antigravity_cli")
    line = { step_index: 1, type: "PLANNER_RESPONSE", created_at: "2026-12-06T09:00:00Z", model: "gemini-3.8-flash-high",
             input_tokens: 10_353, cache_read_tokens: 0, output_tokens: 186 }.to_json

    Insights::Relay.capture_logs(agy, { "logs/c0ffee.transcript.jsonl" => "#{line}\n" }, adapter_for(agy))
    Insights::Relay.capture_logs(@session, { "logs/c0ffee.jsonl" => "#{line}\n" }, adapter_for(@session))

    batch = InsightsOtlpBatch.sole
    assert_equal agy, batch.terminal_session
    assert_equal line, batch.request.dig("resourceLogs", 0, "scopeLogs", 0, "logRecords", 0, "body", "stringValue")
  end

  test "a restored session sends only the transcript lines written since it started" do
    restored = create(:terminal_session, :running, user: @user, project: @project, agent_type: "antigravity_cli",
                                                   restored_from_session_id: @session.id, started_at: Time.iso8601("2026-12-06T10:00:00Z"))
    lines = %w[2026-12-06T09:59:59Z 2026-12-06T10:00:01Z].map { |at| { type: "PLANNER_RESPONSE", created_at: at, input_tokens: 5 }.to_json }

    Insights::Relay.capture_logs(restored, { "logs/c0ffee.transcript.jsonl" => "#{lines.join("\n")}\n" }, adapter_for(restored))

    assert_equal [ lines.last ], InsightsOtlpBatch.sole.request.dig("resourceLogs", 0, "scopeLogs", 0, "logRecords")
                                                 .map { |record| record.dig("body", "stringValue") }
  end

  test "session logs are masked like the agents' records, kept only for an exported project, and a broken one costs only itself" do
    secret = create(:config_item, :secret, scope: @project, name: "DEPLOY_TOKEN", value: "tok_live_9f8e7d6c5b4a")
    @session.config_items << secret
    other = create(:terminal_session, :running, user: @user, project: create(:project, company: @company, owner: @user))
    broken = Object.new
    def broken.blank? = raise(IOError, "storage went away")
    logs = { "logs/http.log" => "#{proxy_entry(body: 'deploy with tok_live_9f8e7d6c5b4a')}\n" }

    Insights::Relay.capture_logs(@session.reload, { "logs/sess_1.messages.jsonl" => broken }.merge(logs),
                                 AgentCredentialsService.for("kiro_cli").adapter)
    Insights::Relay.capture_logs(other, logs, adapter_for(other))

    assert_not_includes Zlib.gunzip(InsightsOtlpBatch.sole.payload), "tok_live_9f8e7d6c5b4a"
  end

  test "due rows of one resource are merged into one request with that resource, and deleted once accepted" do
    3.times { Insights::Relay.capture(logs_payload(@session), [ @session ]) }

    outcome = Insights::Relay.drain(client: @insights)

    assert_equal({ "delivered" => 3, "claimed" => 3 }, outcome[@integration.id])
    assert_equal [ [ :export, { secret: @integration.credentials_data["secret"], signal: "logs" } ] ], @insights.calls
    resource = @insights.exported.sole["resourceLogs"].sole
    assert_equal 3, resource["scopeLogs"].size
    assert_equal 0, InsightsOtlpBatch.count
  end

  test "rows of different resources go in separate requests" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    Insights::Relay.capture(logs_payload(@session, extra_resource: { "service.version" => "2" }), [ @session ])

    Insights::Relay.drain(client: @insights)

    assert_equal [ 1, 1 ], @insights.exported.map { |request| request["resourceLogs"].size }
  end

  test "a drain sends at most MAX_REQUESTS requests, taking turns between signals, and leaves the rest for the next" do
    (Insights::Relay::MAX_REQUESTS + 1).times do |index|
      batch_for(signal: "logs", resource: { "attributes" => [ { "key" => "n", "value" => { "stringValue" => index.to_s } } ] })
    end
    batch_for(signal: "metrics", resource: { "attributes" => [] })

    outcome = Insights::Relay.drain(client: @insights)

    assert_equal Insights::Relay::MAX_REQUESTS, @insights.calls.size
    assert_equal "metrics", @insights.calls.second.last[:signal]
    assert_equal({ "delivered" => Insights::Relay::MAX_REQUESTS, "claimed" => Insights::Relay::MAX_REQUESTS + 2 },
                 outcome[@integration.id])
    assert_equal [ [ "pending", nil ] ] * 2, InsightsOtlpBatch.pluck(:state, :claimed_until)
  end

  test "a rate limit holds the rows until Retry-After and stops the drain" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    Insights::Relay.capture(metrics_payload(@session), [ @session ])
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 429, retry_after: 120) ]
    now = Time.current

    Insights::Relay.drain(client: @insights, now: now)

    assert_equal 1, @insights.calls.size
    assert_in_delta now + 120.seconds, InsightsOtlpBatch.find_by(signal: "logs").next_attempt_at, 1.second
    assert_equal 2, InsightsOtlpBatch.where(state: "pending", claimed_until: nil).count
  end

  test "rows rate limited for a day are given up" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    InsightsOtlpBatch.update_all(created_at: (Insights::Relay::RATE_LIMIT_PATIENCE + 1.minute).ago)
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 429, retry_after: 60) ]

    Insights::Relay.drain(client: @insights)

    batch = InsightsOtlpBatch.sole
    assert_equal "failed", batch.state
    assert_match(/rate limiting/, batch.last_error)
  end

  test "a failing Insights backs the rows off, doubling the wait each time" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    InsightsOtlpBatch.update_all(attempts: 3)
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 503) ]
    now = Time.current

    Insights::Relay.drain(client: @insights, now: now)

    batch = InsightsOtlpBatch.sole
    assert_equal [ "pending", 4, "Insights answered 503" ], [ batch.state, batch.attempts, batch.last_error ]
    assert_in_delta now + 8.minutes, batch.next_attempt_at, 1.second
  end

  test "an Insights that does not answer is tried again" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    @insights.fail_next(:export, Insights::Client::Error.new("Insights is unreachable: SocketError"))

    Insights::Relay.drain(client: @insights)

    batch = InsightsOtlpBatch.sole
    assert_equal [ "pending", 1 ], [ batch.state, batch.attempts ]
    assert_operator batch.next_attempt_at, :>, Time.current
  end

  test "rows that failed every retry are given up, the rest wait for their next one" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    spent = InsightsOtlpBatch.sole
    spent.update_columns(attempts: Insights::Relay::RETRIES)
    Insights::Relay.capture(logs_payload(@session, prompt: "later"), [ @session ])
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 500) ]

    Insights::Relay.drain(client: @insights)

    assert_equal "failed", spent.reload.state
    assert_match(/Gave up after 8 retries: Insights answered 500/, spent.last_error)
    assert_equal [ "pending", 1 ], InsightsOtlpBatch.where.not(id: spent.id).sole.slice(:state, :attempts).values
  end

  test "a refused secret marks the connection broken and keeps the rows for the new one" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 401) ]

    Insights::Relay.drain(client: @insights)

    assert_equal "error", @integration.reload.status
    assert_equal [ "pending", nil ], InsightsOtlpBatch.sole.slice(:state, :claimed_until).values
  end

  test "what Insights refuses is never sent again, and says why" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    Insights::Relay.capture(metrics_payload(@session), [ @session ])
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 200, rejected: 1, message: "unknown event"),
                                 Insights::Client::ExportResult.new(status: 422, message: "two resources") ]

    outcome = Insights::Relay.drain(client: @insights)
    Insights::Relay.drain(client: @insights)

    assert_equal 2, @insights.calls.size
    assert_equal({ "failed" => 2, "claimed" => 2 }, outcome[@integration.id])
    assert_match(/refused 1 of 1 logs records: unknown event/, InsightsOtlpBatch.find_by(signal: "logs").last_error)
    assert_equal "Insights refused the metrics batch: 422 two resources", InsightsOtlpBatch.find_by(signal: "metrics").last_error
  end

  test "a request too large for Insights is split in half" do
    2.times { Insights::Relay.capture(logs_payload(@session), [ @session ]) }
    @insights.export_results = [ Insights::Client::ExportResult.new(status: 413) ]

    Insights::Relay.drain(client: @insights)

    assert_equal [ 2, 1, 1 ], @insights.exported.map { |request| request["resourceLogs"].sole["scopeLogs"].size }
    assert_equal 0, InsightsOtlpBatch.count
  end

  test "a failed row is swept a week after it failed" do
    Insights::Relay.capture(logs_payload(@session), [ @session ])
    InsightsOtlpBatch.update_all(state: "failed", updated_at: 8.days.ago)

    Insights::Relay.drain(client: @insights)

    assert_equal 0, InsightsOtlpBatch.count
  end

  private

  def session_attributes(session)
    [ { "key" => "terminal_session_token", "value" => { "stringValue" => session.route_token } },
      { "key" => UsageStatistics::SessionKey::ATTRIBUTE,
        "value" => { "stringValue" => UsageStatistics::SessionKey.generate(session.route_token) } } ]
  end

  def logs_payload(session, prompt: "deploy it", extra_resource: {})
    resource = [ { "key" => "service.name", "value" => { "stringValue" => "claude-code" } }, *session_attributes(session) ] +
               extra_resource.map { |key, value| { "key" => key, "value" => { "stringValue" => value } } }
    record = { "timeUnixNano" => "1763000000000000000",
               "attributes" => [ { "key" => "event.name", "value" => { "stringValue" => "user_prompt" } },
                                 { "key" => "prompt", "value" => { "stringValue" => prompt } } ] }
    { "resourceLogs" => [ { "resource" => { "attributes" => resource },
                            "scopeLogs" => [ { "scope" => { "name" => "com.anthropic.claude_code.events" },
                                               "logRecords" => [ record ] } ] } ] }
  end

  def spans_payload(session)
    { "resourceSpans" => [ { "resource" => { "attributes" => session_attributes(session) },
                             "scopeSpans" => [ { "spans" => [ { "name" => "chat gpt-5" } ] } ] } ] }
  end

  def batch_for(signal:, resource:)
    key = Insights::OtlpEnvelope::KEYS.fetch(signal)
    scopes = Insights::OtlpEnvelope::SIGNALS.fetch(key)[:scopes]
    create(:insights_otlp_batch, integration: @integration, project: @project, terminal_session: @session, signal: signal,
                                 payload: InsightsOtlpBatch.wrap(key => [ { "resource" => resource, scopes => [ {} ] } ]))
  end

  def metrics_payload(session)
    { "resourceMetrics" => [ { "resource" => { "attributes" => session_attributes(session) },
                               "scopeMetrics" => [ { "metrics" => [ { "name" => "claude_code.cost.usage",
                                                                      "sum" => { "dataPoints" => [ { "asDouble" => 0.1 } ] } } ] } ] } ] }
  end

  def adapter_for(session) = AgentCredentialsService.for(session.agent_type).adapter

  def proxy_entry(body:)
    { ts: "2026-12-06T09:00:00Z", direction: "response", host: "api.x.ai", path: "/v1/responses", status_code: 200,
      body: body, body_encoding: "text" }.to_json
  end

  def attributes(list)
    Array(list).to_h { |kv| [ kv["key"], kv["value"].values.first ] }
  end
end

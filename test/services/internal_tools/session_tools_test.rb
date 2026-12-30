# frozen_string_literal: true

require "test_helper"

class InternalTools::SessionToolsTest < ActiveSupport::TestCase
  setup do
    @runtime = stub_container_runtime
    @company = create(:company)
    @user    = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)

    @session = create(:terminal_session, :running, :agent_session,
      user: @user, project: @project, mode: "non_interactive", initial_prompt: "supervise the run")
  end

  teardown { cleanup_runtime_overrides }

  def list(**params)
    InternalTools::SessionList.new(params: params, session: @session).execute
  end

  def log(target, **params)
    InternalTools::SessionLog.new(params: { session_id: target.id, **params }, session: @session).execute
  end

  def payload(result) = JSON.parse(result[:stdout])

  def ids(result) = payload(result)["sessions"].map { |row| row["id"] }

  def queries_during(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end

  # == session_list ==

  test "lists the project's active sessions and leaves finished ones out" do
    neighbour = create(:terminal_session, :running, :agent_session, user: @user, project: @project)
    finished  = create(:terminal_session, :collected, :agent_session, user: @user, project: @project)

    listed = ids(list)

    assert_includes listed, neighbour.id
    assert_includes listed, @session.id
    assert_not_includes listed, finished.id
  end

  test "state: finished lists the finished ones instead" do
    finished = create(:terminal_session, :collected, :agent_session, user: @user, project: @project)

    assert_equal [ finished.id ], ids(list(state: "finished"))
  end

  test "an unknown state is refused, naming the allowed values" do
    result = list(state: "wedged")

    assert_equal 1, result[:exit_code]
    assert_match(/active, finished, failed, all/, result[:stderr])
  end

  test "a session in another project is never listed" do
    other_project = create(:project, company: @company, owner: @user)
    theirs = create(:terminal_session, :running, :agent_session, user: @user, project: other_project)

    assert_not_includes ids(list(state: "all")), theirs.id
  end

  test "a session its owner keeps private is listed and counted, without its error" do
    other = create(:user, share_completed_sessions: false)
    create(:company_membership, user: other, company: @company, role: :employee)
    theirs = create(:terminal_session, :failed, :agent_session, user: other, project: @project,
                                       cost_cents: 40, initial_prompt: "secret plan", error_message: "secret plan failed")

    listed = payload(list(state: "failed"))
    row = listed["sessions"].sole

    assert_equal 1, listed["total"]
    assert_equal [ theirs.id, false, 40, other.email ], row.values_at("id", "viewable", "cost_cents", "owner")
    assert_not_includes row.to_s, "secret plan"

    other.update!(share_completed_sessions: true)
    shared = payload(list(state: "failed"))["sessions"].sole

    assert_equal [ true, "secret plan failed" ], shared.values_at("viewable", "error_message")
  end

  test "logins and tool setups are left out, as on the Sessions & Runs list" do
    create(:terminal_session, :running, session_type: "tool_setup", user: @user, project: @project)
    create(:terminal_session, :auth_setup, :running, user: @user, project: @project)

    assert_equal [ @session.id ], ids(list(state: "all"))
  end

  test "rows carry the workflow linkage but not the metadata blob" do
    neighbour = create(:terminal_session, :running, user: @user, project: @project,
                       session_type: "workflow_step",
                       metadata: { "workflow_run_id" => 42, "step_run_id" => 7, "step_name" => "Build",
                                   "initial_prompt" => "secret plan" })

    row = payload(list)["sessions"].find { |candidate| candidate["id"] == neighbour.id }

    assert_equal 42, row["workflow_run_id"]
    assert_equal "Build", row["step_name"]
    assert_not_includes row.keys, "metadata"
    assert_not_includes row.to_s, "secret plan"
  end

  test "the caller's own row is flagged so an agent does not mistake itself for a neighbour" do
    rows = payload(list)["sessions"]

    assert rows.find { |row| row["id"] == @session.id }["self"]
  end

  test "limit is clamped to the cap" do
    create_list(:terminal_session, 3, :running, :agent_session, user: @user, project: @project)

    assert_equal 1, ids(list(limit: 1)).size
    assert_equal 4, ids(list(limit: 5_000)).size
    assert_equal 100, payload(list(limit: 5_000))["limit"]
  end

  test "offset pages through every session of the project, past what one page holds" do
    finished = create_list(:terminal_session, 5, :collected, :agent_session, user: @user, project: @project)

    pages = [ 0, 2, 4 ].map { |offset| payload(list(state: "finished", limit: 2, offset: offset)) }

    assert_equal finished.map(&:id).sort, pages.flat_map { |page| page["sessions"].map { |row| row["id"] } }.sort
    assert_equal [ 5, 5, 5 ], pages.map { |page| page["total"] }
    assert_equal [ true, true, false ], pages.map { |page| page["has_more"] }
  end

  test "created_from and created_until take whole days" do
    _before, first, last, _after = [
      Time.utc(2026, 11, 15, 23, 59), Time.utc(2026, 11, 16, 0, 0),
      Time.utc(2026, 11, 22, 23, 59), Time.utc(2026, 11, 23, 0, 0)
    ].map { |at| create(:terminal_session, :collected, :agent_session, user: @user, project: @project, created_at: at) }

    listed = payload(list(state: "all", created_from: "2026-11-16", created_until: "2026-11-22"))

    assert_equal [ last.id, first.id ], listed["sessions"].map { |row| row["id"] }
    assert_equal 2, listed["total"]
  end

  test "sort orders the rows by cost" do
    cheap, dear = [ 5, 90 ].map do |cents|
      create(:terminal_session, :collected, :agent_session, user: @user, project: @project, cost_cents: cents)
    end

    assert_equal [ dear.id, cheap.id ], ids(list(state: "finished", sort: "cost_cents"))
    assert_equal [ cheap.id, dear.id ], ids(list(state: "finished", sort: "cost_cents", direction: "asc"))
  end

  test "an unreadable day and an unknown sort column are refused" do
    assert_match(/created_from must be a day as YYYY-MM-DD/, list(created_from: "last week")[:stderr])
    assert_match(/created_at, cost_cents, total_tokens, duration_seconds/, list(sort: "name")[:stderr])
  end

  test "listing more sessions costs no more queries and still reports each wait reason" do
    pool = SessionAdmissionPool.create!(key: "project:#{@project.id}", limit: 10, policy_revision: 1)
    admit = lambda do |reason|
      neighbour = create(:terminal_session, :running, :agent_session, user: @user, project: @project)
      SessionAdmission.create!(terminal_session: neighbour, session_admission_pool: pool, wait_reason: reason)
      neighbour
    end
    admit.call("concurrency_limit")
    one = queries_during { list }
    queued = Array.new(3) { admit.call("namespace_quota") }

    assert_equal one, queries_during { list }
    rows = payload(list)["sessions"].index_by { |row| row["id"] }
    queued.each { |neighbour| assert_equal "namespace_quota", rows[neighbour.id]["wait_reason"] }
  end

  # == session_log ==

  test "reads a neighbour live and reports how long it has been silent" do
    @runtime.set_terminal_pane("compiling…\nstill compiling\n", last_output_at: 90.seconds.ago)
    neighbour = create(:terminal_session, :running, :agent_session, user: @user, project: @project)

    body = payload(log(neighbour))

    assert_equal "live", body["source"]
    assert_match(/still compiling/, body["log"])
    assert_in_delta 90, body["idle_seconds"], 5
  end

  test "the tail is short by default and capped when a bigger one is asked for" do
    @runtime.set_terminal_pane(Array.new(2_500) { |i| "line #{i}" }.join("\n"))
    neighbour = create(:terminal_session, :running, :agent_session, user: @user, project: @project)

    assert_equal InternalTools::SessionLog::DEFAULT_LINES, payload(log(neighbour))["log"].lines.size
    assert_equal 2_000, InternalTools::SessionLog::MAX_LINES
    assert_equal 1_500, payload(log(neighbour, lines: 1_500))["log"].lines.size
    assert_equal InternalTools::SessionLog::MAX_LINES, payload(log(neighbour, lines: 5_000))["log"].lines.size
  end

  test "a quota error in the tail is surfaced as a verdict" do
    @runtime.set_terminal_pane("API Error: Your credit balance is too low to run this request\n")
    neighbour = create(:terminal_session, :running, :agent_session, user: @user, project: @project)

    assert payload(log(neighbour))["quota_error"].present?
  end

  test "a session in another project cannot be read" do
    other_project = create(:project, company: @company, owner: @user)
    theirs = create(:terminal_session, :running, :agent_session, user: @user, project: other_project)

    result = log(theirs)

    assert_equal 1, result[:exit_code]
    assert_match(/not found in this project/, result[:stderr])
  end

  test "a session its owner keeps private cannot be read" do
    other = create(:user)
    create(:company_membership, user: other, company: @company, role: :employee)
    theirs = create(:terminal_session, :running, :agent_session, user: other, project: @project)

    result = log(theirs)

    assert_equal 1, result[:exit_code]
    assert_match(/not found in this project/, result[:stderr])
  end

  # == session_log_full ==

  def log_full(target, session: @session, **params)
    InternalTools::SessionLogFull.new(params: { session_id: target.id, **params }, session: session).execute
  end

  def finished_with_log(content, user: @user, project: @project)
    finished = create(:terminal_session, :collected, :agent_session, user: user, project: project)
    create(:session_log, terminal_session: finished, name: "terminal_output.log",
           file: SessionLogUploader.upload(StringIO.new(content), :store),
           file_size: content.bytesize, content_type: "text/plain")
    finished
  end

  test "session_log_full writes the whole stored log, without ANSI sequences, to the caller's workspace" do
    lines = Array.new(3_000) { |i| "\e[32mline #{i}\e[0m" }
    finished = finished_with_log("#{lines.join("\n")}\nlast line\n")

    body = payload(log_full(finished))

    assert_equal "/workspace/session-logs/session-#{finished.id}.log", body["path"]
    written = @runtime.read_file(nil, body["path"])
    assert_equal 3_001, body["lines"]
    assert_equal written.bytesize, body["bytes"]
    assert_equal 3_001, written.lines.size
    assert_match(/\Aline 0\n/, written)
    assert_match(/last line\n\z/, written)
    assert_not_includes written, "\e["
  end

  test "session_log_full refuses a session that is still running" do
    neighbour = create(:terminal_session, :running, :agent_session, user: @user, project: @project)

    result = log_full(neighbour)

    assert_equal 1, result[:exit_code]
    assert_match(/has not ended/, result[:stderr])
    assert_match(/session_log/, result[:stderr])
  end

  test "session_log_full says so when no log was stored" do
    finished = create(:terminal_session, :collected, :agent_session, user: @user, project: @project)

    result = log_full(finished)

    assert_equal 1, result[:exit_code]
    assert_match(/No terminal log was captured/, result[:stderr])
  end

  test "session_log_full does not read a session of another project or a private one" do
    other_project = create(:project, company: @company, owner: @user)
    theirs = finished_with_log("secret plan\n", project: other_project)
    other = create(:user)
    create(:company_membership, user: other, company: @company, role: :employee)
    other.update!(share_completed_sessions: false)
    private_one = finished_with_log("private\n", user: other)

    [ theirs, private_one ].each do |target|
      result = log_full(target)

      assert_equal 1, result[:exit_code]
      assert_match(/not found in this project/, result[:stderr])
    end
    assert_empty @runtime.written_paths
  end
end

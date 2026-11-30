# frozen_string_literal: true

require "test_helper"

# Runners::Infrastructure::Operations::Queue (docs/design/agent-runtimes/DESIGN.md §2.3, §6.1, §6.4):
# the enqueue, its wake-up and op results. The long-poll is exercised through
# the gateway in test/integration/runner_gateway_operations_test.rb.
class Runners::Infrastructure::Operations::QueueTest < ActiveSupport::TestCase
  setup do
    @environment = create(:runner_environment)
    @pubsub = ActionCable.server.pubsub
    @pubsub.clear_messages(channel(@environment))
  end

  test "an op is pending with its environment's next sequence, and the sequence is per environment" do
    other = create(:runner_environment, runner: @environment.runner)

    first = enqueue
    second = enqueue
    elsewhere = enqueue(other)

    assert_equal [ 1, 2, 1 ], [ first, second, elsewhere ].map(&:sequence)
    assert [ first, second, elsewhere ].all?(&:pending?)
    assert_equal [ @environment.runner_id, @environment.company_id ], [ first.runner_id, first.company_id ]
  end

  test "an enqueue only inserts the op: its caller wakes the environment's polls after the commit" do
    operation = RunnerOperation.transaction { enqueue }
    assert_empty @pubsub.broadcasts(channel(@environment)), "the enqueue publishes nothing itself"

    Runners::Infrastructure::Operations::Queue.wake(operation)

    assert_equal [ { "type" => "op_enqueued", "sequence" => 1 } ],
                 @pubsub.broadcasts(channel(@environment)).map { |message| JSON.parse(message) }
  end

  test "a rolled-back enqueue leaves nothing to wake" do
    RunnerOperation.transaction do
      enqueue
      raise ActiveRecord::Rollback
    end

    assert_empty @pubsub.broadcasts(channel(@environment))
    assert_equal 0, RunnerOperation.count
  end

  test "Run.call enqueues, wakes, waits and answers the outcome, and refuses to run inside a transaction" do
    session = holder
    Runners::Infrastructure::Operations::Queue.stubs(:await).returns(stub(state: "completed", result: { "data" => {} }))

    outcome = Runners::Infrastructure::Operations::Run.call(@environment, session, op: "env.reset", payload: {},
                                                                                   deadline_at: 1.minute.from_now)

    assert outcome.ok?
    assert_equal [ { "type" => "op_enqueued", "sequence" => 1 } ],
                 @pubsub.broadcasts(channel(@environment)).map { |message| JSON.parse(message) }
    RunnerOperation.transaction do
      assert_raises(Runners::Errors::InTransaction) do
        Runners::Infrastructure::Operations::Run.call(@environment, session, op: "env.reset", payload: {}, deadline_at: 1.minute.from_now)
      end
    end
  end

  test "the sequence stays unique within an environment" do
    enqueue

    duplicate = RunnerOperation.new(runner_environment: @environment, sequence: 1, op: "env.reset", state: :pending,
                                    deadline_at: 1.minute.from_now)
    assert_raises(ActiveRecord::RecordNotUnique) { duplicate.save! }
  end

  test "a payload that is not an object is refused" do
    assert_raises(ArgumentError) do
      Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "exec", payload: "rm -rf /", deadline_at: 1.minute.from_now,
                                                 session: holder)
    end
  end

  test "each result status maps to its state, and the first result wins" do
    { "ok" => "completed", "error" => "failed", "expired" => "expired" }.each do |status, state|
      operation = enqueue

      Runners::Infrastructure::Operations::Queue.record_result!(operation, status: status, exit_code: 0)

      operation.reload
      assert_equal state, operation.state
      assert_equal({ "exit_code" => 0 }, operation.result)
      assert_nil operation.encrypted_payload

      Runners::Infrastructure::Operations::Queue.record_result!(operation, status: "ok", exit_code: 1)
      assert_equal [ state, { "exit_code" => 0 } ], [ operation.reload.state, operation.result ]
    end
  end

  test "the stored result is the known fields, a nil one left out" do
    operation = enqueue

    Runners::Infrastructure::Operations::Queue.record_result!(operation, status: "error", exit_code: 1, stdout: "out", stderr: nil,
                                                  data: { "size" => 3 }, error: { "class" => "E", "message" => "m" })

    assert_equal({ "exit_code" => 1, "stdout" => "out", "data" => { "size" => 3 },
                   "error" => { "class" => "E", "message" => "m" } }, operation.reload.result)
    assert operation.failed?
  end

  test "both a session op and an environment op record the session they are for, and both need the session that holds the machine" do
    session = holder

    operation = Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "exec", payload: { "cmd" => [ "true" ] },
                                                           deadline_at: 1.minute.from_now, session: session)
    reset = Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "env.reset", payload: {}, deadline_at: 1.minute.from_now,
                                                       session: session)

    assert_equal session, operation.terminal_session
    assert_equal session, reset.terminal_session, "the row records it, the wire does not carry it (RunnerGatewayOperationResource)"
    assert_raises(ArgumentError) do
      Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "exec", payload: {}, deadline_at: 1.minute.from_now, session: nil)
    end
    other = create(:runner_environment, runner: @environment.runner)
    assert_nil Runners::Infrastructure::Operations::Queue.enqueue!(other, op: "exec", payload: {}, deadline_at: 1.minute.from_now, session: session),
               "a machine the session does not hold gets nothing"
    assert_equal 2, RunnerOperation.count
  end

  # The holder was read before the pause; the machine changed hands during it.
  test "an op read for a session that has since released the machine is not created, an env.reset included" do
    first = holder
    observed = RunnerEnvironment.find(@environment.id)
    Runners::Infrastructure::Store::Environments.free!(observed, first)
    second = create(:runner_session, environment: @environment, runner_environment: nil)
    Runners::Core::Allocation.acquire!(second)

    late = %w[exec env.reset].map do |op|
      Runners::Infrastructure::Operations::Queue.enqueue!(observed, op: op, payload: {}, deadline_at: 1.minute.from_now, session: first)
    end

    assert_equal [ nil, nil ], late
    assert_equal 0, RunnerOperation.count
    assert_empty @pubsub.broadcasts(channel(@environment)), "nothing woke the runner"
    assert_equal second.id, @environment.reload.current_session_id
  end

  test "await returns the op once it has its result" do
    operation = enqueue
    Runners::Infrastructure::Operations::Queue.record_result!(operation, status: "ok", data: { "removed_volumes" => [] })

    awaited = Runners::Infrastructure::Operations::Queue.await(operation)

    assert_equal [ "completed", { "data" => { "removed_volumes" => [] } } ], [ awaited.state, awaited.result ]
  end

  test "await expires an op the runner did not answer at its deadline, without the sweep's grace" do
    operation = enqueue(deadline_at: 1.second.ago)
    waits = 0

    awaited = Runners::Infrastructure::Operations::Queue.await(operation, on_wait: -> { waits += 1 })

    assert_equal 0, waits, "an op past its deadline is not waited for"
    assert awaited.expired?
    assert_nil awaited.encrypted_payload
    assert_not_nil awaited.completed_at
    Runners::Infrastructure::Operations::Queue.record_result!(awaited, status: "ok")
    assert awaited.reload.expired?, "a late result changes nothing"
  end

  test "the sweep expires ops past their deadline, pending or delivered, and leaves the others" do
    pending = enqueue(deadline_at: 2.minutes.ago)
    delivered = enqueue(deadline_at: 2.minutes.ago)
    delivered.update!(state: :delivered, delivered_at: 3.minutes.ago)
    in_grace = enqueue(deadline_at: 5.seconds.ago)
    future = enqueue(deadline_at: 5.minutes.from_now)
    answered = enqueue(deadline_at: 2.minutes.ago)
    Runners::Infrastructure::Operations::Queue.record_result!(answered, status: "ok")

    assert_equal 2, Runners::Infrastructure::Operations::Queue.expire_overdue!

    assert_equal %w[expired expired pending pending completed],
                 [ pending, delivered, in_grace, future, answered ].map { |op| op.reload.state }
    assert_nil pending.encrypted_payload
    assert_nil delivered.encrypted_payload
    assert_not_nil in_grace.encrypted_payload
  end

  test "the prune deletes every finished op after seven days, and the sequence goes on from the environment's counter" do
    other = create(:runner_environment, runner: @environment.runner)
    old = 3.times.map { enqueue }
    open_op = enqueue
    other_op = enqueue(other)
    (old + [ other_op ]).each { |op| Runners::Infrastructure::Operations::Queue.record_result!(op, status: "ok") }
    young = enqueue
    Runners::Infrastructure::Operations::Queue.record_result!(young, status: "error")
    newest = enqueue
    Runners::Infrastructure::Operations::Queue.record_result!(newest, status: "ok")
    RunnerOperation.where(id: old + [ other_op, newest ]).update_all(completed_at: 8.days.ago)

    assert_equal 5, Runners::Infrastructure::Operations::Queue.prune!

    assert_equal [ open_op.id, young.id ].sort, RunnerOperation.pluck(:id).sort
    assert_equal newest.sequence + 1, enqueue.sequence, "the next sequence follows the newest op, which the prune deleted"
    assert_equal other_op.sequence + 1, enqueue(other).sequence
  end

  test "a deleted session's ops are deleted with it, and the sequence does not go back" do
    session = holder
    ops = 2.times.map do
      Runners::Infrastructure::Operations::Queue.enqueue!(@environment, op: "exec", payload: { "cmd" => [ "true" ] },
                                                 deadline_at: 1.minute.from_now, session: session)
    end
    ops.each { |op| Runners::Infrastructure::Operations::Queue.record_result!(op, status: "ok") }
    acknowledged = ops.last.sequence
    Runners::Infrastructure::Store::Environments.free!(@environment, session)

    session.destroy!
    @holders = nil

    assert_equal 0, RunnerOperation.where(id: ops).count
    assert_operator enqueue.sequence, :>, acknowledged, "the runner's `after` does not hide the next op"
  end

  private

  def enqueue(environment = @environment, deadline_at: 1.minute.from_now)
    Runners::Infrastructure::Operations::Queue.enqueue!(environment, op: "env.reset", payload: {}, deadline_at: deadline_at,
                                              session: holder(environment))
  end

  # The session that holds the machine, which every op of it needs.
  def holder(environment = @environment)
    @holders ||= {}
    @holders[environment.id] ||= environment.reload.current_session ||
                                 create(:runner_session, :holding, environment: environment)
  end

  def channel(environment)
    Runners::Infrastructure::Operations::Queue.channel_for(environment.id)
  end
end

# frozen_string_literal: true

module ContainerRuntime
  # The host runner of one or more `manual` machines, in the test process: it
  # answers every op Runners::Infrastructure::Operations::Queue.enqueue! puts on a machine's queue, the
  # moment it is enqueued, with the result runner/protocol/PROTOCOL.md §6
  # specifies for it, against an in-memory machine (FakeMachine). That is the
  # boundary ContainerRuntime::RunnerRuntime talks to: the queue and the op
  # results, not the gateway's HTTP, which RunnerGatewayOperationsTest and the
  # conformance fixtures cover, nor the Go runner's Docker calls, which its own
  # tests cover.
  #
  #   runner = ContainerRuntime::FakeHostRunner.new(environment)
  #   runner.machine.on_exec { |cmd| [ "out", "", 0 ] }
  #   ... RunnerRuntime calls ...
  #   runner.operations  # => [{ op:, session_id:, payload: }, ...]
  #   runner.stop
  #
  # RunnerRuntime finds a call's session from the admission whose `runtime_id`
  # the call's id is; `FakeHostRunner.identify!` writes that admission for a
  # test that drives the runtime without AdmittedPhaseActivity.
  #
  # `answer_with` replaces the answer of one op name, to simulate a runner that
  # expires an op, a reset that fails, or one that never answers (`:none`).
  class FakeHostRunner
    # The runner's output cap (PROTOCOL.md §6): a stream or file over it comes
    # back through the upload the payload offers (§6.5), and without one a
    # stream is cut and a file refused.
    OUTPUT_CAP = 1 << 20

    attr_reader :machine, :operations

    def initialize(*environments, machine: nil)
      @environment_ids = environments.map(&:id)
      @machine = machine || FakeMachine.new(key: environments.first.key)
      @operations = []
      @overrides = {}
      @subscriber = ActiveSupport::Notifications.subscribe("enqueued.runner_operations") do |*, payload|
        answer(payload[:operation]) if @environment_ids.include?(payload[:environment_id])
      end
    end

    def stop
      ActiveSupport::Notifications.unsubscribe(@subscriber)
    end

    # The session's admission, with `runtime_id` as AdmittedPhaseActivity
    # writes it: the cleanup identity before the create, the container's name
    # after it.
    def self.identify!(session, runtime_id = "runner-session-#{session.id}")
      pool = SessionAdmissionPool.find_or_create_by!(key: "fake-host-runner") do |created|
        created.limit = 100
        created.policy_revision = 1
      end
      admission = SessionAdmission.find_or_initialize_by(terminal_session_id: session.id)
      admission.session_admission_pool ||= pool
      admission.update!(runtime_kind: RunnerRuntime.name, runtime_id: runtime_id)
      admission
    end

    # `result` is a Hash in the shape of a result body (PROTOCOL.md §5.5), or
    # `:none` for no answer at all.
    def answer_with(op, result = nil, &block)
      @overrides[op] = block || ->(*) { result }
    end

    def ops
      operations.pluck(:op)
    end

    private

    def answer(operation)
      payload = operation.payload
      session_id = (operation.terminal_session_id if operation.session_op?)
      @operations << { op: operation.op, session_id: session_id, payload: payload }
      result = @overrides[operation.op]&.call(payload, session_id) || run(operation.op, payload, session_id)
      return if result == :none

      Runners::Infrastructure::Operations::Queue.record_result!(operation, **result.symbolize_keys)
    end

    def run(op, payload, session_id)
      case op
      when "container.start", "host.start" then container_start(payload, session_id)
      when "container.stop", "host.stop" then container_stop(session_id)
      when "env.reset" then ok("data" => { "removed_containers" => machine.reset, "removed_volumes" => [] })
      when "env.scrub" then ok("data" => { "removed_containers" => machine.reset, "outputs_emptied" => false })
      when "status" then status(session_id)
      else session_op(op, payload, session_id)
      end
    end

    def container_start(payload, session_id)
      container = machine.container
      return mismatch(container, session_id) if container&.session_id && container.session_id != session_id
      return error("container_exists", "the environment already has #{container.name}") if container

      # The runner always pulls the image, then creates and starts the container.
      machine.pull(payload)
      container = machine.start(session_id, payload)
      ok("data" => { "container_id" => container.id, "name" => container.name })
    end

    def container_stop(session_id)
      container = machine.container
      return error("no_session_container", "the environment has no session container") if container.nil?
      return mismatch(container, session_id) if container.session_id != session_id

      ok("data" => { "removed" => machine.stop(session_id) })
    end

    def status(session_id)
      container = machine.container
      return ok("data" => { "state" => "missing" }) if container.nil?
      return mismatch(container, session_id) if container.session_id != session_id

      data = { "state" => container.running ? "running" : "terminated", "container_id" => container.id, "name" => container.name }
      data.merge!("exit_code" => container.exit_code, "oom_killed" => container.oom_killed) unless container.running
      ok("data" => data)
    end

    def session_op(op, payload, session_id)
      container = machine.container
      return error("no_session_container", "the environment has no session container") if container.nil?
      return mismatch(container, session_id) if container.session_id != session_id

      case op
      when "exec"
        return error("no_session_container", "the session container is not running") unless container.running

        stdout, stderr, code = machine.exec(payload.fetch("cmd"))
        exec_result(payload, code, "stdout" => stdout, "stderr" => stderr)
      when "write_file"
        return error("write_failed", "writing #{payload['path']} failed") unless machine.write(payload)

        ok
      when "read_file"
        content = container.files[payload.fetch("path")]
        return error("file_not_found", "#{payload['path']} does not exist") if content.nil?

        read_file_result(payload, content)
      when "logs"
        tail = container.files["/tmp/terminal_output.log"].to_s
        ok("data" => { "tail" => tail, "size" => tail.bytesize, "truncated" => false })
      else
        error("unsupported_op", "the fake runner does not implement #{op}")
      end
    end

    def exec_result(payload, code, streams)
      result = { "exit_code" => code, "data" => { "stdout_truncated" => false, "stderr_truncated" => false } }
      streams.each do |name, text|
        text = text.to_s
        slot = payload.dig("uploads", name)
        if text.bytesize <= OUTPUT_CAP
          result[name] = text
        elsif slot
          (result["data"]["uploads"] ||= {})[name] = upload(slot, text)
        else
          result[name] = text.byteslice(0, OUTPUT_CAP).scrub("")
          result["data"]["#{name}_truncated"] = true
        end
      end
      ok(result)
    end

    def read_file_result(payload, content)
      return ok("data" => { "content" => Base64.strict_encode64(content), "size" => content.bytesize }) if content.bytesize <= OUTPUT_CAP

      slot = payload.dig("uploads", "content")
      return error("file_too_large", "#{payload['path']} is over the output cap") if slot.nil?

      ok("data" => { "size" => content.bytesize, "uploads" => { "content" => upload(slot, content) } })
    end

    # What the runner does with a slot: it puts the bytes where the slot's
    # `id` is, in Shrine's cache storage, and names the upload.
    def upload(slot, bytes)
      Shrine.storages[:cache].upload(StringIO.new(bytes), slot.fetch("id"))
      { "id" => slot.fetch("id"), "size" => bytes.bytesize }
    end

    def mismatch(container, session_id)
      error("session_mismatch", "the session container #{container.name} is not session #{session_id}'s")
    end

    def ok(fields = {})
      { "status" => "ok" }.merge(fields)
    end

    def error(klass, message)
      { "status" => "error", "error" => { "class" => klass, "message" => message } }
    end
  end

  # The one session container of a machine, as the host runner and the Docker
  # daemon see it, shared by FakeHostRunner and, in the runtime contract test,
  # by the fake Docker Engine DockerRuntime calls.
  class FakeMachine
    Container = Struct.new(:id, :name, :session_id, :payload, :running, :exit_code, :oom_killed, :files,
                           keyword_init: true)

    attr_reader :container, :images, :execs
    attr_accessor :key, :fail_writes

    def initialize(key: "aixle-env")
      @key = key
      @images = []
      @execs = []
      @on_exec = ->(_cmd) { [ "", "", 0 ] }
    end

    def on_exec(&block)
      @on_exec = block
    end

    def pull(payload) = images << payload["image"]

    def start(session_id, payload = {}, name: "aixle-#{key}-#{session_id}")
      @container = Container.new(id: SecureRandom.hex(32), name: name, session_id: session_id, payload: payload,
                                 running: true, exit_code: nil, oom_killed: false, files: {})
    end

    def exit!(code, oom_killed: false)
      container.running = false
      container.exit_code = code
      container.oom_killed = oom_killed
    end

    def stop(session_id)
      return false unless container&.session_id == session_id

      @container = nil
      true
    end

    def reset
      removed = [ container&.name ].compact
      @container = nil
      removed
    end

    def exec(cmd)
      execs << cmd
      @on_exec.call(cmd)
    end

    def write(payload)
      return false if fail_writes

      container.files[payload.fetch("path")] = Base64.strict_decode64(payload.fetch("content"))
      true
    end
  end
end

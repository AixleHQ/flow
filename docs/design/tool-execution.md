# Tool Execution Framework

**Date:** 2026-02-23 (v1)
**Status:** Implemented
**Author:** Artem Petrov + AI Analysis

---

## Related Documents

| Document | Description |
|----------|-------------|
| [Workflow Architecture](../architecture/workflows.md) | Workflow, Step, SubStep data model and execution flow |
| [Architecture](../architecture/index.md) | Core architecture decisions, tech stack |

---

## Overview

Unified framework for executing all tool types through a single strategy hierarchy. Replaces the split execution model (Ruby handlers vs Docker strategies) with a clean three-tier architecture.

Key design principles:
- **One strategy hierarchy** for all container-based tools (custom and internal)
- **App tools** execute in-process, container tools always go through Temporal
- **ToolResult** persists all container execution outputs to Shrine (S3), never in Temporal payload
- **Presigned URLs** for result delivery — agent downloads files via `curl`, never bloats context window

---

## 1. Tool Execution Modes

### 1.1 `execution_mode` field

```ruby
class Tool < ApplicationRecord
  enumerize :execution_mode, in: %i[app container], default: :container
end
```

| Mode | What it means | Examples |
|------|---------------|---------|
| `app` | Executes in Rails process, synchronous, no container | list_sub_steps, mark_sub_step, finish_session, read_tool_result |
| `container` | Runs in Docker via Temporal workflow, async, produces ToolResult | custom tools (user-defined Docker images); DSL-defined internal container tools |

### 1.2 Routing

```ruby
class Tool < ApplicationRecord
  def execute(parameters: {}, project: nil, session: nil, timeout: 300)
    case execution_mode.to_sym
    when :app
      InternalToolExecutor.execute(self, parameters, session)
    when :container
      start_container_execution(
        parameters: parameters, project: project,
        session: session, timeout: timeout
      )
    end
  end
end
```

App tools return `{ exit_code:, stdout:, stderr: }` directly.

Container tools create `ToolResult` (state: `processing`), fire Temporal `start_workflow` (async), and return `{ exit_code: 0, stdout: tool_result.execution_id }`. Agent uses `read_tool_result` to fetch status and download URLs later.

---

## 2. Strategy Hierarchy

```
ContainerStrategies::BaseStrategy          (generic phases, cleanup, runtime)
  │
  ├── AgentBaseStrategy                    (agent containers)
  │     ├── AgentAuthStrategy
  │     └── AgentSessionStrategy
  │           └── WorkflowStepStrategy     (non-interactive workflow step sessions)
  │
  └── ToolStrategy                         (shared base for ALL tool execution)
        │
        │  Provides: phase_config, start_container, exec,
        │            timeout handling, result persistence to ToolResult
        │
        ├── CustomToolStrategy             (user-created container tools)
        │     Data from: Tool model (docker_image, command, tool_files)
        │     Security: sandboxed (no docker socket, limited resources)
        │     Output: stdout/stderr only
        │
        └── InternalToolStrategy           (DSL-based definitions)
              Data from: DSL `define` blocks
              Security: per-definition (can mount docker socket, bind paths)
              Output: stdout/stderr + files from container
```

`WorkflowStepStrategy` (subclass of `AgentSessionStrategy`) is not part of the
tool-execution hierarchy — it runs workflow step agent sessions — but is listed
here for completeness of the `ContainerStrategies` tree.

### 2.1 ToolStrategy (shared base)

All tool containers share identical lifecycle: pull → create → start → wait → persist result → cleanup.

```ruby
module ContainerStrategies
  class ToolStrategy < BaseStrategy
    DEFAULT_TIMEOUT = 300
    MAX_TIMEOUT = 1800
    TIMEOUT_EXIT_CODE = 124

    def phase_config(phase)
      case phase
      when :start_container then { timeout: 300 }
      when :exec            then { timeout: exec_timeout }
      when :cleanup         then { timeout: 60, always: true }
      else                       { timeout: 120 }
      end
    end

    def before_create_container(**)
      {
        image: resolve_image,
        cmd: build_cmd,
        working_dir: build_working_dir,
        env_vars: build_env_vars,
        labels: build_labels,
        host_config: build_host_config
      }
    end

    def start_container(container_id:, **)
      container = resolve_container(container_id)
      runtime.start_container(container)
      {}
    end

    def exec(container_id:, **)
      container = resolve_container(container_id)
      start_time = Time.current

      begin
        Timeout.timeout(exec_timeout) do
          wait_result = runtime.wait_container(container)
          exit_code = wait_result["StatusCode"] || wait_result[:StatusCode] || -1
          logs = runtime.container_logs(container)
          duration_ms = ms_since(start_time)

          persist_result(exit_code:, stdout: logs[:stdout].to_s,
                         stderr: logs[:stderr].to_s, duration_ms:)

          { tool_result_id: input[:tool_result_id], exit_code:, status: "done" }
        end
      rescue Timeout::Error
        handle_timeout(container, start_time)
      end
    end

    private

    def exec_timeout
      [input[:timeout] || DEFAULT_TIMEOUT, MAX_TIMEOUT].min
    end

    def persist_result(exit_code:, stdout:, stderr:, duration_ms:, error_msg: nil)
      tr = ToolResult.find(input[:tool_result_id])
      tr.complete!(exit_code:, stdout:, stderr:, duration_ms:, error: error_msg)
    end

    def handle_timeout(container, start_time)
      container.kill rescue nil
      logs = runtime.container_logs(container) rescue { stdout: "", stderr: "" }
      duration_ms = ms_since(start_time)

      persist_result(exit_code: TIMEOUT_EXIT_CODE, stdout: logs[:stdout].to_s,
                     stderr: logs[:stderr].to_s, duration_ms:,
                     error_msg: "Timed out after #{exec_timeout}s")

      { tool_result_id: input[:tool_result_id], exit_code: TIMEOUT_EXIT_CODE, status: "failed" }
    end

    def ms_since(start_time)
      ((Time.current - start_time) * 1000).to_i
    end
  end
end
```

### 2.2 CustomToolStrategy

Handles all user-created container tools. Data comes from `Tool` model fields.

```ruby
module ContainerStrategies
  class CustomToolStrategy < ToolStrategy
    def before_create_container(**)
      tool = input[:tool]
      raise ArgumentError, "Tool requires docker_image" if tool.docker_image.blank?
      super
    end

    def resolve_image = input[:tool].docker_image
    def build_working_dir = "/workspace"

    def build_cmd
      command = interpolate_command(input[:tool].command.presence || "/bin/sh", parameters)
      return ["/bin/sh", "-c", command] unless stages_files?

      ["/bin/sh", "-c",
       "until [ -e #{START_GATE} ]; do sleep 0.2 2>/dev/null || sleep 1; done; exec /bin/sh -c #{Shellwords.escape(command)}"]
    end

    def start_container(container_id:, **)
      super
      return {} unless stages_files?

      runtime.wait_for_ready(resolve_container(container_id))
      store_tool_files(container_id)
      open_start_gate(container_id)

      {}
    end

    def build_env_vars
      env = {}
      (input[:parameters] || {}).each { |k, v| env[k.to_s.upcase.gsub(/[^A-Z0-9_]/, "_")] = v.to_s }
      env.merge!(resolve_config_items)
      inject_project_env(env)
      env.map { |k, v| "#{k}=#{v}" }
    end

    def build_labels
      tool = input[:tool]
      { "aixle.type" => "tool_execution",
        "aixle.tool_id" => tool.id.to_s,
        "aixle.tool_name" => tool.name }
    end

    def build_host_config = build_host_config_with_limits

    private

    def stages_files?
      input[:tool].tool_files.any?
    end

    def store_tool_files(container_id)
      input[:tool].tool_files.each do |tf|
        content = tf.binary? ? verified_bytes(tf) : (tf.content || "")
        mode = executable_path?(tf.path) ? 0o755 : 0o644
        runtime.write_file!(container_id, tf.path, content, mode: mode)
      end
    rescue ContainerRuntime::WriteFileError => e
      raise ImageNotWritable.new(e, working_dir: build_working_dir) if e.permission_denied? && e.path.to_s.start_with?("#{build_working_dir}/")

      raise
    end

    # ... open_start_gate, gate_opened?, gate_present?, interpolate_command, verified_bytes, executable_path?, resolve_config_items, inject_project_env
  end
end
```

**Files:** the tool's files are written once the container is up, then the start gate opens and the command runs. A write refused with `Permission denied` under `/workspace` raises `ImageNotWritable`: the image is the tool owner's to fix, so the failure is benign and is not reported to Sentry. When the gate's write fails without an answer from the container, the strategy checks for about 5 seconds (longer when the checks themselves stall) whether the gate file is there or the container has ended; if so, the command has started and the run goes on to `exec`, which collects its result.

**Security:** No bind mounts, no docker socket. `build_host_config_with_limits` applies Settings-based memory/CPU/pids limits.

**Output:** Stdout/stderr only. No file collection from container.

### 2.3 InternalToolStrategy (DSL)

Declarative tool definitions. One class, many tools.

```ruby
module ContainerStrategies
  class InternalToolStrategy < ToolStrategy

    # --- DSL Definition ---

    class Definition
      attr_reader :name, :opts

      def initialize(name)
        @name = name
        @opts = {
          timeout: 300, memory: 1.gigabyte, cpu_quota: 50_000,
          working_dir: "/workspace",
          output_files: []
        }
      end

      def image(v)         = tap { @opts[:image] = v }
      def timeout(v)       = tap { @opts[:timeout] = v }
      def memory(v)        = tap { @opts[:memory] = v }
      def cpu_quota(v)     = tap { @opts[:cpu_quota] = v }
      def working_dir(v)   = tap { @opts[:working_dir] = v }
      def output_files(v)  = tap { @opts[:output_files] = v }

      def cmd(&block)      = tap { @opts[:cmd] = block }
      def env(&block)      = tap { @opts[:env] = block }
      def binds(&block)    = tap { @opts[:binds] = block }
      def prepare(&block)  = tap { @opts[:prepare] = block }
    end

    # --- Registry ---

    class << self
      def registry = @registry ||= {}

      def define(name, &block)
        defn = Definition.new(name)
        defn.instance_eval(&block)
        registry[name.to_s] = defn
      end

      def build_for(name, params:, session:, tool_result_id:, timeout: nil)
        defn = registry[name.to_s]
        raise ArgumentError, "No internal tool definition: #{name}" unless defn

        prepared = run_prepare(defn, params, session)
        new(prepared.merge(
          definition: defn,
          tool_result_id: tool_result_id,
          timeout: timeout || defn.opts[:timeout]
        ))
      end

      private

      def run_prepare(defn, params, session)
        base = params.symbolize_keys.merge(session: session)
        prep = defn.opts[:prepare]
        prep ? prep.call(base).symbolize_keys : base
      end
    end

    # --- Tool Definitions ---
    #
    # The registry currently ships with no `define` blocks — no internal
    # container tools are registered yet. The DSL below shows the shape a
    # definition takes. `prepare` runs in-process before the container starts
    # (e.g. clone a repo, write config); `cmd`/`env`/`binds` build the
    # container invocation; `output_files` collects artifacts back into the
    # ToolResult. Illustrative example (a repo linter):
    #
    #   define :linter do
    #     image "some-registry/linter:latest"
    #     timeout 600
    #     memory 2.gigabytes
    #     working_dir "/code"
    #
    #     prepare { |input|
    #       repo = input[:session].repositories.find(input[:repository_id])
    #       input.merge(repo_path: RepoCloneService.ensure_cloned(repo))
    #     }
    #
    #     cmd  { |input| ["analyze", "-f", input[:format] || "json", "/code"] }
    #     binds { |input| ["#{input[:repo_path]}:/code:ro"] }
    #   end

    # --- Phase overrides ---

    def resolve_image = defn.opts[:image]
    def build_working_dir = defn.opts[:working_dir]
    def build_cmd = resolve_callable(defn.opts[:cmd])

    def build_env_vars
      hash = resolve_callable(defn.opts[:env]) || {}
      hash.map { |k, v| "#{k}=#{v}" }
    end

    def build_labels
      { "aixle.type" => "internal_tool", "aixle.tool" => defn.name.to_s }
    end

    def build_host_config
      cfg = defn.opts
      hc = base_host_config.merge(
        "Memory" => cfg[:memory], "MemorySwap" => cfg[:memory],
        "CpuPeriod" => 100_000, "CpuQuota" => cfg[:cpu_quota]
      )
      binds_val = resolve_callable(cfg[:binds]) || []
      hc["Binds"] = binds_val if binds_val.any?
      hc
    end

    # Internal tools can collect files from container
    def before_cleanup(container_id: nil, **)
      paths = defn.opts[:output_files]
      return {} if paths.blank? || container_id.blank?

      container = resolve_container(container_id)
      tr = ToolResult.find(input[:tool_result_id])
      tr.attach_output_files(container, paths, runtime)
      {}
    end

    private

    def defn = input[:definition]
    def exec_timeout = defn.opts[:timeout]

    def resolve_callable(val)
      val.is_a?(Proc) ? val.call(input) : val
    end
  end
end
```

---

## 3. ToolResult Model

Persists all container execution outputs. No text columns in DB — everything heavy goes to Shrine/S3.

### 3.1 Schema

```ruby
class CreateToolResults < ActiveRecord::Migration[7.2]
  def change
    create_table :tool_results do |t|
      t.string :execution_id, null: false, index: { unique: true }
      t.string :state, null: false, default: "processing"
      t.references :tool, null: false, foreign_key: true
      t.references :terminal_session, foreign_key: true
      t.references :step_run, foreign_key: true
      t.integer :exit_code
      t.string :error
      t.integer :duration_ms
      t.text :stdout_data    # shrine
      t.text :stderr_data    # shrine
      t.text :result_data_data  # shrine (parsed JSON)
      t.text :output_data    # shrine (files archive)
      t.timestamps
    end
  end
end
```

### 3.2 Model

```ruby
class ToolResult < ApplicationRecord
  include ToolResultUploader::Attachment(:stdout)
  include ToolResultUploader::Attachment(:stderr)
  include ToolResultUploader::Attachment(:result_data)
  include ToolResultUploader::Attachment(:output)

  belongs_to :tool
  belongs_to :terminal_session, optional: true
  belongs_to :step_run, optional: true

  validates :execution_id, presence: true, uniqueness: true
  validates :state, presence: true, inclusion: {
    in: %w[processing completed failed expired]
  }

  scope :stale, ->(age) { where(state: %w[completed failed]).where("created_at < ?", age.ago) }

  def self.generate_id
    "tr-#{SecureRandom.hex(12)}"
  end

  def complete!(exit_code:, stdout:, stderr:, duration_ms:, error: nil)
    attrs = {
      state: error.nil? && exit_code == 0 ? :completed : :failed,
      exit_code: exit_code,
      error: error || (exit_code != 0 ? "Exited with code #{exit_code}" : nil),
      duration_ms: duration_ms
    }

    attrs[:stdout] = string_to_io(stdout, "stdout.txt", "text/plain") if stdout.present?
    attrs[:stderr] = string_to_io(stderr, "stderr.txt", "text/plain") if stderr.present?

    parsed = try_parse_json(stdout)
    if parsed
      attrs[:result_data] = string_to_io(parsed.to_json, "result_data.json", "application/json")
    end

    update!(attrs)
  end

  def attach_output_files(container, paths, runtime)
    collected = {}
    paths.each do |path|
      content = read_file_from_container(container, path, runtime)
      collected[File.basename(path)] = content if content.present?
    end
    return if collected.empty?

    archive = TarGzPacker.pack(collected)
    self.output = { io: StringIO.new(archive), filename: "output.tar.gz",
                    content_type: "application/gzip" }
    save!
  end

  private

  def string_to_io(content, filename, content_type)
    { io: StringIO.new(content), filename: filename, content_type: content_type }
  end

  def try_parse_json(text)
    return nil if text.blank?
    parsed = JSON.parse(text)
    parsed.is_a?(Hash) || parsed.is_a?(Array) ? parsed : nil
  rescue JSON::ParserError
    nil
  end

  def read_file_from_container(container, path, runtime)
    result = runtime.exec(container, ["cat", path])
    return nil unless result[2].zero?
    result[0].join
  rescue StandardError
    nil
  end
end
```

### 3.3 Uploader

```ruby
class ToolResultUploader < Shrine
  plugin :activerecord
  plugin :determine_mime_type, analyzer: :marcel, analyzer_options: { filename_fallback: true }
  plugin :pretty_location
  plugin :restore_cached_data
  plugin :cached_attachment_data

  def generate_location(io, record: nil, name: nil, **)
    return super unless record.is_a?(ToolResult)

    "tool_results/#{record.execution_id}/#{name}/#{super(io).split('/').last}"
  end
end
```

### 3.4 States

```
processing  →  completed    (exit_code == 0, no error)
     │
     └──────→  failed       (exit_code != 0, or timeout, or crash)
                              error: "Timed out after 600s"
                              error: "Exited with code 1"
                              error: "Container OOM killed"

completed  →  expired       (cleanup activity)
failed     →  expired       (cleanup activity)
```

### 3.5 Cleanup

Configurable retention (`TOOL_RESULTS_RETENTION_DAYS`, default 30), no `expires_at`
column. The `tool_result_cleanup_workflow` Temporal schedule runs
`Activities::ToolResults::CleanupActivity` every hour. It:

- deletes the stored stdout, stderr, result data and output files of completed and
  failed results older than the retention, and marks them `expired`. The execution
  id, exit code, duration and error stay. At most 5,000 results per run, so a
  backlog drains over several runs.
- marks results still `processing` after 60 minutes as `failed`.

---

## 4. Resource

`ToolResultResource` (`app/resources/tool_result_resource.rb`) is the Alba resource an
agent receives for a result. It keeps Ruby's snake_case keys (`transform_keys :none`) and
returns `execution_id`, `state`, `exit_code`, `error`, `duration_ms`, `created_at`,
`tool_name`, and, for each stored attachment (`stdout`, `stderr`, `result_data`,
`output`), a presigned `*_url` valid for an hour plus its `*_size`. A `url_host` param
rewrites the scheme, host, and port of those URLs, for callers that reach storage through
a different host.

Nil attachments produce nil attributes — the resource returns only what exists. Agent
receives ~200-400 bytes through MCP.

---

## 5. MCP Integration

### 5.1 tools/call handler

```ruby
# Tools::CallExecutor.execute — reached from MCPController through Tools::MCPRequestHandler

def execute_tool(tool, arguments, session)
  if tool.execution_mode_app?
    # Sync: direct result
    tool.execute(parameters: arguments || {}, project: session.project, session: session)
  else
    # Async: create ToolResult, start Temporal workflow, return execution_id
    tool_result = ToolResult.create!(
      tool: tool,
      terminal_session: session,
      step_run: session.step_run,
      execution_id: ToolResult.generate_id,
      state: :processing
    )

    tool.execute(
      parameters: arguments || {},
      project: session.project,
      session: session,
      tool_result_id: tool_result.id
    )

    { exit_code: 0, stdout: tool_result.execution_id }
  end
end
```

### 5.2 Response format

**App tool** (sync) — result directly in MCP response:

```json
{
  "content": [{ "type": "text", "text": "[{\"id\":1,\"name\":\"Overview\",\"status\":\"completed\"}]" }]
}
```

**Container tool** (async) — execution_id only:

```json
{
  "content": [{ "type": "text", "text": "tr-a1b2c3d4e5f6e7a8" }]
}
```

### 5.3 read_tool_result (app tool)

```ruby
module InternalTools
  class ReadToolResult < Base
    def execute
      tr = ToolResult.find_by(execution_id: params[:tool_result_id])
      return error("Tool result not found") unless tr

      success(ToolResultResource.new(tr, params: { url_host: asset_host }).to_json)
    end
  end
end
```

`asset_host` is where the agent's container downloads from: `ContainerRuntime.callback_url(:container_assets, session)`
(§4, `url_host`). Agent receives serialized metadata with presigned download URLs:

```json
{
  "execution_id": "tr-a1b2c3d4e5f6e7a8",
  "tool_name": "linter",
  "state": "completed",
  "exit_code": 0,
  "duration_ms": 3200,
  "stdout_url": "https://minio:9000/store/tool_results/tr-.../stdout/stdout.txt?X-Amz-Expires=3600&...",
  "stdout_size": 524288,
  "result_data_url": "https://minio:9000/store/tool_results/tr-.../result_data/result_data.json?...",
  "result_data_size": 245000
}
```

Agent then downloads via shell:
```bash
curl -sS -o /workspace/linter.json "<result_data_url>"
```

URLs expire in 1 hour. Agent can call `read_tool_result` again to get fresh URLs.

---

## 6. Tool#execute — Updated Routing

```ruby
class Tool < ApplicationRecord
  enumerize :execution_mode, in: %i[app container], default: :container

  WORKFLOW_TIMEOUT = 3600

  def execute(parameters: {}, project: nil, session: nil, timeout: 300, tool_result_id: nil)
    case execution_mode.to_sym
    when :app
      InternalToolExecutor.execute(self, parameters, session)
    when :container
      start_container_execution(
        parameters:, project:, session:, timeout:, tool_result_id:
      )
    end
  end

  private

  def start_container_execution(parameters:, project:, session:, timeout:, tool_result_id:)
    strategy = build_strategy(parameters:, project:, session:, timeout:, tool_result_id:)
    workflow_id = "tool-exec-#{id}-#{SecureRandom.hex(8)}"

    TemporalService.start_workflow(
      TemporalWorkflowRegistry.container_workflow,
      { tool_id: id, tool_result_id: tool_result_id,
        parameters: parameters, project_id: project&.id,
        timeout: timeout, manifest: strategy.build_manifest },
      id: workflow_id,
      execution_timeout: WORKFLOW_TIMEOUT
    )
  end

  def build_strategy(parameters:, project:, session:, timeout:, tool_result_id:)
    if ContainerStrategies::InternalToolStrategy.registered?(name)
      ContainerStrategies::InternalToolStrategy.build_for(
        name, params: parameters, session: session,
        tool_result_id: tool_result_id, timeout: timeout
      )
    else
      ContainerStrategies::CustomToolStrategy.new(
        tool: self, parameters: parameters, project: project,
        timeout: timeout, tool_result_id: tool_result_id
      )
    end
  end
end
```

---

## 7. Security Model

| Aspect | Custom tools | Internal container tools |
|--------|-------------|------------------------|
| Docker socket | **Never** | **Never** (the `docker_socket!` option was removed: a tool holding the host socket is root on the host) |
| Bind mounts | **None** | Per-definition (`binds` block) |
| Network | aixle docker network | aixle docker network |
| Memory/CPU | Settings-based limits | Per-definition (can override) |
| Image source | User-specified | Hardcoded in DSL |
| File collection | **No** (stdout only) | **Yes** (`output_files`) |

Custom tools are sandboxed: no host filesystem access, no docker socket, resource-limited. Internal tools can be privileged because definitions are code-reviewed and hardcoded.

---

## 8. Handler Classes

`InternalToolExecutor` routes `app`-mode tools to Ruby handler classes.

`InternalTools::Base` is the base class for app-mode handlers (list_sub_steps, mark_sub_step, finish_session, read_tool_result).

> **Historical note:** the migration to this framework is complete. The
> pre-framework classes (`ToolExecutionStrategy`, `CodeClimateStrategy`,
> `InternalTools::CodeClimate`) have been removed; their responsibilities now
> live in `CustomToolStrategy` and `InternalToolStrategy`.

---

## 9. Adding a New Tool

### New custom tool (user-created)

No code changes. User creates Tool record via UI:
- `docker_image`, `command`, `tool_files` — standard fields
- `execution_mode: :container` (default)
- `source: "db"`, scoped to a project

### New internal app tool

Create an `InternalTools::Base` subclass, e.g. `app/services/internal_tools/my_tool.rb`, with a
`tool do … end` block (display name, description, tags, input schema, `inject_when`, `user_attachable`)
and an `execute` method. Nothing is seeded by hand: `Tools::Registry` collects the `tool` blocks, and
`Tools::Reconciler` projects each into a `source: "code"`, `execution_mode: "app"` row on deploy
(`platform_tools:seed`) and at boot.

`inject_when` is for plumbing only: a tool a session needs to work at all. A new tool leaves it out and is
served only when a workflow, a step or the session attaches it
(see [tool-attachment.md](tool-attachment.md)). A static test pins the names that have an `inject_when` rule.

### New internal container tool

1. Add `define :my_tool` block in `InternalToolStrategy`
2. Nothing creates its `tools` row: `Tools::Reconciler` writes app-mode rows only, and no internal container
   tool is registered today. A container-mode row with the definition's name is routed to it by
   `Tool#build_strategy`.

```ruby
# Example: adding Semgrep (15 lines)
define :semgrep do
  image "returntocorp/semgrep"
  timeout 300
  memory 1.gigabyte
  working_dir "/src"

  prepare { |input|
    repo = input[:session].repositories.find(input[:repository_id])
    input.merge(repo_path: RepoCloneService.ensure_cloned(repo))
  }

  binds { |input| ["#{input[:repo_path]}:/src:ro"] }
  cmd { |_| ["scan", "--json", "--config=auto", "/src"] }
end
```

---

## 10. Temporal Payload

Temporal workflow payload is always small:

**Input:**
```ruby
{ tool_id: 42, tool_result_id: 123, parameters: { repository_id: 1 },
  project_id: 5, timeout: 600, manifest: { ... } }
```

**Activity result (from exec phase):**
```ruby
{ tool_result_id: 123, exit_code: 0, status: "done" }
```

All heavy data (stdout, stderr, files) goes to ToolResult → Shrine → S3. Temporal never sees more than ~500 bytes per activity.

---

## 11. Migration Status

This framework is fully implemented: the `execution_mode` column, `tool_results`
table, `ToolResult` model + uploader + `ToolResultResource`, the `ToolStrategy` /
`CustomToolStrategy` / `InternalToolStrategy` hierarchy, `InternalTools::ReadToolResult`,
and the `Tool#execute` routing are all in place. The pre-framework strategy
classes have been removed (see §8).

---

## 12. Open Questions

| # | Question | Status |
|---|----------|--------|
| 1 | Container-accessible URL for presigned S3 links (minio host from inside docker network) | Need to verify `Settings.container_asset_host` works for presigned URLs |
| 2 | TarGzPacker utility — new class or use existing gem? | TBD |
| 3 | Should `read_tool_result` poll (agent calls multiple times) or should we add a `wait_for_tool_result` with timeout? | Agent polls, simpler |
| 4 | Shrine multiple attachments on one model — any gotchas with `pretty_location` plugin? | Test during implementation |

---

_Document v1, 2026-02-23_

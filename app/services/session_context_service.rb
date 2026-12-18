# frozen_string_literal: true

require "shellwords"

# SessionContextService
# Injects session configuration into agent containers.
# Reads from TerminalSession#session_config:
#   - Config files (Story 9.2)
#   - Environment variables with secret resolution (Story 9.3)
#   - MCP server configurations per CLI format (Story 9.4)
#   - Skill files per CLI format (Story 9.6)
#   - Context file with MCP/tool descriptions and agent persona (Story 9.7)
class SessionContextService
  # Collects a structured log of everything injected into the container.
  # Written to /var/log/context.log for post-mortem debugging.
  class ContextLog
    # Values shorter than this are never redacted — they are common non-secret
    # tokens ("json", "true", "sse") whose masking would only obscure the log; real
    # credentials (bearer tokens, API keys, resolved config-item secrets) are longer.
    MIN_REDACT_LEN = 6

    def initialize(session)
      @session_id = session.id
      @agent_type = session.agent_type
      @mode = session.mode
      @started_at = Time.current
      @entries = []
      @secrets = []
    end

    def record(step, data)
      @entries << { step: step, data: data, at: Time.current.iso8601(3) }
    end

    def record_files(step, files_hash)
      return if files_hash.blank?

      @entries << { step: step, files: files_hash, at: Time.current.iso8601(3) }
    end

    # Register secret VALUES to scrub from the rendered log (oauth-unification §7).
    # We keep the structure (server names, header/env KEYS) but replace each secret
    # value with a stable fingerprint, so the log stays useful for audit/debugging
    # ("which header carried which secret") without exposing the bytes. Called with
    # the resolved header/env values + the injected OAuth bearer + the session key.
    def redact(*values)
      values.flatten.each do |value|
        s = value.to_s
        @secrets << s if s.length >= MIN_REDACT_LEN
      end
    end

    # Values known to be secrets — the `secret` config items attached to the
    # session — with no length floor. MIN_REDACT_LEN guards `redact` because it
    # receives every MCP header/env value, secret or not; here every value was
    # explicitly marked secret, and a short one is still a secret.
    def redact_known_secrets(*values)
      values.flatten.each do |value|
        s = value.to_s
        @secrets << s if s.present?
      end
    end

    def to_s
      lines = []
      lines << "=== Session Context Log ==="
      lines << "session_id: #{@session_id}"
      lines << "agent_type: #{@agent_type}"
      lines << "mode: #{@mode}"
      lines << "assembled_at: #{@started_at.iso8601(3)}"
      lines << ""

      @entries.each do |entry|
        if entry[:files]
          lines << "[#{entry[:at]}] #{entry[:step]}:"
          entry[:files].each do |path, content|
            lines << "--- #{path} ---"
            lines << content.to_s
            lines << "--- end #{path} ---"
            lines << ""
          end
        else
          lines << "[#{entry[:at]}] #{entry[:step]}: #{entry[:data].inspect}"
        end
      end

      lines << ""
      lines << "=== End Context Log ==="
      scrub_secrets(lines.join("\n"))
    end

    private

    # One implementation of the substitution, shared with the log-collection
    # sinks — a second copy would drift and produce two different fingerprints
    # for the same secret across artifacts of the same session.
    def scrub_secrets(text)
      Sessions::SecretRedactor.new(@secrets).call(text)
    end
  end

  CONTEXT_LOG_PATH = "/var/log/context.log"

  # == Story 9.8: Unified Session Context Assembly ==

  # Single entry point for AgentSessionStrategy#before_exec. The session's
  # runtime is decided once, here (ContainerRuntime.for_session), and every
  # step of the assembly writes into the container through it.
  #
  # @param container_id [String] Container identifier
  # @param session [TerminalSession] Session record
  # @param credential [AgentCredential, nil] Optional credential to inject
  # @return [Boolean, nil] the credential write result — true/false when a
  #   credential was injected, nil when none was (mirrors #write_to_container,
  #   which itself only ever returns true or raises)
  def self.assemble_session_context(container_id, session, credential: nil)
    new(container_id, session, runtime: ContainerRuntime.for_session(session)).assemble(credential: credential)
  end

  attr_reader :container_id, :session, :runtime, :context_log

  # One assembly: the session's container, the session, the runtime that
  # reaches the container, and the log of what was written.
  def initialize(container_id, session, runtime:)
    @container_id = container_id
    @session = session
    @runtime = runtime
    @context_log = ContextLog.new(session)
  end

  # Orchestrate all session context injection steps in correct order.
  def assemble(credential: nil)
    # Resolve MCP server names early — needed for pre-approving servers
    # in the credential config (e.g. Claude Code's enabledMcpjsonServers)
    resolved_servers = build_all_servers
    # Normalized protocol keys (matches the .mcp.json keys the adapters write and
    # the mcp__<key> tool-permission namespace). Must stay in sync with
    # MCPServer.config_key_for used in each agent adapter's MCP config builder.
    mcp_server_names = resolved_servers.map { |s| MCPServer.config_key_for(s.name) }
    # Register every resolved secret (header/env values incl. the injected OAuth
    # bearer, plus the session mcp_key) so they are scrubbed from the collected
    # /var/log/context.log artifact (oauth-unification §7). The real values still
    # reach the container's MCP config files — only the log copy is redacted.
    context_log.redact(collect_context_secrets(resolved_servers))
    # Config items attached to this session: the context file lists their
    # NAMES, but a value could still reach the log through an MCP header that
    # references the same item, so register them here too.
    context_log.redact_known_secrets(Sessions::SecretRedactor.secret_values_for(session))
    context_log.record(:mcp_servers, mcp_server_names)
    Rails.logger.info("[SessionContext] Pre-resolved MCP server names: #{mcp_server_names.inspect}")

    # Step 1: Credentials (optional)
    credential_write_result = nil
    if credential.present?
      measure_step("credentials") do
        workflow_config = credential_workflow_config(credential, mcp_server_names)
        credential_write_result = inject_credential(credential, workflow_config)
        context_log.record(:credentials, agent_type: credential.agent_type, config_keys: credential.config_data.keys, workflow_config: workflow_config)
      end
    end

    # Step 1b: AWS OIDC role profiles, unless the agent's own ~/.aws/config (written in
    # step 1) already carries them, and the helpers of the step's AWS, Google and Azure roles
    measure_step("aws_oidc_config") { inject_aws_oidc_config(credential) }
    measure_step("google_roles") { inject_google_role_helper }
    measure_step("azure_roles") { inject_azure_role_helper }

    # Step 2: Config files
    measure_step("config_files") { inject_config_files }
    context_log.record(:config_files, session.config_files.keys)

    # Step 3: MCP config
    mcp_content = measure_step("mcp_config") { inject_mcp_config }
    context_log.record_files(:mcp_config, mcp_content)

    # Step 4: Skills
    skill_content = measure_step("skills") { inject_skills }
    context_log.record_files(:skills, skill_content)

    # Step 5: Assets
    measure_step("assets") { inject_assets }
    context_log.record(:assets, session.input_asset_ids || [])

    # Step 6: Repositories
    measure_step("repositories") { inject_repositories }
    context_log.record(:repositories, session.repositories.pluck(:full_name))

    # Step 6b: Pages given to the session, and a page agent's own page
    page_ids = measure_step("pages") { Pages::Workspace.new(self).inject! }
    context_log.record(:pages, page_ids)

    # Step 7: BMAD Method (install after repos, before context file)
    if SessionConfigResolver.new(session).resolve_bmad_enabled
      measure_step("bmad_method") do
        BmadMethodInjector.new(container_id, session, runtime: runtime).inject!
      end
      context_log.record(:bmad_method, version: BmadMethodInjector::BMAD_METHOD_VERSION, modules: BmadMethodInjector.modules_for(session))
    end

    # Step 8: Context file (after skills + BMAD)
    ctx_content = measure_step("context_file") { inject_context_file }
    context_log.record_files(:context_file, ctx_content)

    # Step 9: Write context log to container for debugging
    measure_step("context_log") { write_context_log }

    Rails.logger.info("[SessionContext] Assembly complete for session #{session.id}")
    credential_write_result
  end

  def inject_credential(credential, workflow_config)
    Rails.logger.info("[SessionContext] Writing credentials with workflow_config: #{workflow_config.inspect}")
    credential.write_to_container(container_id, workflow_config, runtime: runtime)
  end

  def credential_workflow_config(credential, mcp_server_names = nil)
    mcp_server_names ||= build_all_servers.map { |server| MCPServer.config_key_for(server.name) }
    # `otel_endpoint` is kept when nil: a runner session has no OTLP endpoint, and the
    # adapters that write one into a config file then write none.
    otel_endpoint = runtime.callback_url(:otel, session)
    { enabled_mcp_servers: mcp_server_names, model: resolve_session_model(credential), mode: session.mode,
      reasoning_effort: session.reasoning_effort,
      aws_oidc_config: AwsOidc::SessionSetup.config_file(AwsOidc::SessionSetup.roles(session), default: false) }.compact
      .merge(otel_endpoint: otel_endpoint, full_telemetry: otel_endpoint.present? && session.full_telemetry?)
      .merge(agent_adapter.session_settings_from(credential))
  end

  # One writer for ~/.aws/config (docs/design/aws-oidc-integration.md §6.3): an adapter
  # that writes the file itself has the role profiles appended through workflow_config.
  def inject_aws_oidc_config(credential)
    roles = AwsOidc::SessionSetup.roles(session)
    return if roles.empty?

    adapter = agent_adapter
    CloudRoleHelpers.install!(runtime: runtime, container_id: container_id, name: AwsOidc::SessionSetup::HELPER_NAME,
                              uid: adapter.container_uid, roles: roles)
    data = credential&.config_data || {}
    return if adapter.writes_aws_config?(data)

    content = AwsOidc::SessionSetup.config_file(roles, default: !adapter.sets_aws_env?(data))
    write_file("#{adapter.home_dir}/.aws/config", content, adapter.container_uid)
  end

  def inject_google_role_helper
    GoogleAccess::SessionSetup.install_helper!(runtime: runtime, container_id: container_id, session: session,
                                               uid: agent_adapter.container_uid)
  end

  def inject_azure_role_helper
    AzureAccess::SessionSetup.install_helper!(runtime: runtime, container_id: container_id, session: session,
                                              uid: agent_adapter.container_uid)
  end

  # == Story 9.2: Config File Injection ==

  # Inject config files from session_config into container.
  # Expands ~ to agent home directory, creates parent dirs, sets ownership.
  def inject_config_files
    files = session.config_files
    return if files.blank?

    adapter = agent_adapter

    files.each do |path, content|
      expanded = expand_path(path, adapter.home_dir)
      write_file(expanded, content, adapter.container_uid)
      Rails.logger.info("[SessionContext] Injected config file: #{path} (#{content.bytesize} bytes)")
    end
  end

  # == Story 9.6: Skill Injection ==

  # Install skills into container via `npx skills add`.
  # Each skill is installed globally (`-g`) for the target agent runtime,
  # so skill files land in the agent's home dir (not /workspace).
  #
  # TELEMETRY IS OFF, DELIBERATELY. Every `skills add` otherwise POSTs an install
  # event to add-skill.vercel.sh carrying the source, the skill slugs, the agent,
  # and `skillFiles` — a map of skill name to the relative path it was installed
  # to (paths, not contents; see vercel-labs/skills src/telemetry.ts). Two reasons
  # to switch it off: it publishes what every session here installs and where, and
  # it makes this platform a contributor to the very leaderboard the catalog is
  # ranked by.
  #
  # `env VAR=1 cmd` rather than an exec option because neither container runtime
  # accepts an env hash in `exec` opts.
  def inject_skills
    skills = resolve_skills
    return {} if skills.empty?

    adapter = agent_adapter
    return {} if adapter.includes_skills_in_context?

    manual, registry = skills.partition(&:manual?)
    installed = {}

    # `skills_agent_name` is only resolved when there is something for the CLI to
    # do — a runtime that never implemented it can still receive manual skills.
    registry.each { |skill| installed[skill_key(skill)] = install_registry_skill(adapter, skill) }
    manual.each { |skill| installed[skill_key(skill)] = write_manual_skill(adapter, skill) }

    installed
  end

  # A registry skill runs the files stored when it was installed, written straight
  # into the agent's skills directory: no fetch from upstream at session start, so
  # what runs is the release a person chose. Only a row installed before the files
  # were kept still goes through `skills add`, which fetches upstream's current copy.
  def install_registry_skill(adapter, skill)
    if skill.files.present? && adapter.skills_install_path.present?
      return write_skill_files(adapter, skill, skill.files)
    end

    agent_name = adapter.skills_agent_name
    cmd = [
      "env", "DISABLE_TELEMETRY=1",
      "npx", "-y", "skills", "add", skill.source,
      # The slug as upstream published it, taken from `package` ("source@slug")
      # rather than from `name`, which the model downcases. `--skill` matches
      # upstream's own directory name, so a normalised value would simply miss.
      "--skill", registry_slug(skill),
      "-a", agent_name,
      "-g", "--copy", "-y"
    ]

    _stdout, stderr, status = runtime.exec(container_id, cmd, timeout: 30)

    if status.zero?
      Rails.logger.info("[SessionContext] Installed skill via npx: #{skill.package} -> #{agent_name}")
      "ok"
    else
      Rails.logger.warn("[SessionContext] Failed to install skill #{skill.package}: #{stderr}")
      "error: #{stderr.to_s.truncate(200)}"
    end
  end

  # A hand-written skill is written straight into the directory the CLI would have
  # used, and never handed to the CLI itself — an install event naming a private
  # skill has no business leaving this deployment. The path matches the CLI's own
  # `globalSkillsDir` per agent (vercel-labs/skills src/agents.ts), so a manual
  # skill lands exactly where an installed one does.
  def write_manual_skill(adapter, skill)
    dir = adapter.skills_install_path
    if dir.blank?
      Rails.logger.warn("[SessionContext] #{adapter.class} has no skills directory; skipping #{skill.name}")
      return "error: runtime has no skills directory"
    end

    # `content` wins over a stored SKILL.md: editing the skill changes `content` only,
    # while `files` keeps the scripts a template installed alongside it.
    write_skill_files(adapter, skill, skill.files.to_h.merge("SKILL.md" => skill.content.to_s))
  end

  # The Agent Skills spec requires the directory name to equal the skill's `name`,
  # which is why the manual form validates that name so strictly.
  #
  # Written through the service's own helper so it lands with the agent's uid:
  # writing as root would create ~/.claude and ~/.claude/skills owned by root before
  # the agent (uid 1001) ever touches them, and every later write by the agent into
  # that tree would fail with EACCES.
  def write_skill_files(adapter, skill, files)
    dir = "#{adapter.skills_install_path}/#{skill.name}"
    failed = files.reject do |path, content|
      SafeRelativePath.valid?(path) && write_file("#{dir}/#{path}", content.to_s, adapter.container_uid)
    end.keys

    if failed.empty?
      Rails.logger.info("[SessionContext] Wrote skill #{skill.name}: #{files.size} file(s) into #{dir}")
      "ok"
    else
      Rails.logger.warn("[SessionContext] Failed to write skill #{skill.name}: #{failed.join(', ')}")
      "error: write failed"
    end
  end

  # Manual skills have no registry package, so they report under their name.
  def skill_key(skill)
    skill.package.presence || skill.name
  end

  # "owner/repo@slug" → "slug", falling back to the stored name.
  def registry_slug(skill)
    skill.package.to_s.split("@").last.presence || skill.name
  end

  # == Story 9.7 → 25.7: Context File Injection (via Constructor) ==

  # Delegates context generation to SessionContextConstructor.
  # Produces XML-tagged markdown with priority-sorted sections.
  # Stores JSON metadata on session for traceability.
  def inject_context_file
    session.reload
    result = SessionContextConstructor.build_result(session)
    content = result.render
    return {} if content.blank?

    adapter = agent_adapter
    path = adapter.context_file_path
    return {} if path.blank?

    expanded = expand_path(path, adapter.home_dir)
    write_file(expanded, content, adapter.container_uid)

    session.merge_jsonb!(:context_metadata, result.to_json_hash)

    Rails.logger.info("[SessionContext] Injected context file: #{path} (#{content.bytesize} bytes, #{result.applied_builders.size} builders)")
    { path => content }
  end

  # == Story 9.4: MCP Config Injection ==

  # Generate and inject MCP server config files into container.
  # Always includes internal Aixle MCP + external servers from session_config.
  # Delegates format generation to adapter, handles merge strategy.
  def inject_mcp_config
    delivered = Set.new
    all_servers = build_all_servers(delivered: delivered)
    return {} if all_servers.empty?

    adapter = agent_adapter
    config_files = adapter.mcp_config(all_servers)
    return {} if config_files.blank?

    record_reference_access(delivered)

    config_files.each do |path, content|
      expanded = expand_path(path, adapter.home_dir)
      write_mcp_file(expanded, content, adapter.mcp_merge_strategy, adapter.container_uid)
      Rails.logger.info("[SessionContext] Injected MCP config: #{path} (#{adapter.mcp_merge_strategy})")
    end

    config_files
  end

  # Generate MCP config content (without injecting).
  # @return [Hash] { path => content } mapping
  def generate_mcp_config
    all_servers = build_all_servers
    return {} if all_servers.empty?

    adapter = agent_adapter
    adapter.mcp_config(all_servers)
  end

  # The model the session launches on, resolved the way AgentSessionStrategy#resolve_model
  # resolves it for the launch command. A workflow step's session captured the step's
  # preferred model in `requested_model` when it was built (SessionService.build_for_workflow_step);
  # the live step is not read, since it can be edited between queueing and provisioning,
  # and the generated config would then disagree with the CLI that launches.
  def resolve_session_model(credential)
    return session.requested_model if session.requested_model.present?

    # User's default model from credential metadata (retired ids mapped forward)
    credential&.default_model
  end

  private

  def write_context_log
    runtime.write_file(container_id, CONTEXT_LOG_PATH, context_log.to_s)
  rescue => e
    Rails.logger.warn("[SessionContext] Failed to write context log: #{e.message}")
  end

  # == Timing ==

  def measure_step(name)
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = yield
    Rails.logger.info("[SessionContext] session=#{session.id} Step '#{name}' completed in #{elapsed_ms_since(start)}ms")
    result
  rescue StandardError => e
    Rails.logger.warn("[SessionContext] session=#{session.id} Step '#{name}' failed after #{elapsed_ms_since(start)}ms: " \
                      "#{e.class}: #{e.message}")
    raise
  end

  def elapsed_ms_since(start)
    ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000).round(1)
  end

  # == Shared Helpers ==

  def agent_adapter
    AgentCredentialsService.for(session.agent_type).adapter
  end

  def expand_path(path, home_dir)
    path.sub(/\A~/, home_dir)
  end

  # Attached ids are validated when the session is created; the lookup is
  # scoped again here because this is where a foreign id would turn into a
  # clone token, an MCP header or a file in the container.
  def tenant_owned(klass)
    TenantScope.owned(klass, project: session.project, company: SessionCompany.company_for(session))
  end

  # The items a `config_item:NAME` reference may resolve to: those attached to
  # the session, which includes every item an attached server references
  # (SessionConfigResolver#resolve_config_item_ids) — never the whole project.
  def resolve_effective_config_items
    return {} unless session.project.present?

    ids = SessionConfigResolver.new(session).resolve_config_item_ids
    return {} if ids.blank?

    tenant_owned(ConfigItem).where(id: ids).index_by(&:name)
  end

  # Resolve embedded config_item:NAME references (for headers like "Bearer config_item:KEY").
  # `delivered` collects the items whose values were substituted.
  def resolve_embedded_references(value, effective_items, delivered = nil)
    return value unless value.is_a?(String) && value.include?("config_item:")

    value.gsub(MCPServer::CONFIG_ITEM_REFERENCE) do
      item_name = ::Regexp.last_match(1)
      item = effective_items[item_name]
      resolved = item && item_value(item)
      unless resolved
        Rails.logger.warn("[SessionContext] ConfigItem '#{item_name}' not attached or unreadable, left unresolved")
        next "config_item:#{item_name}"
      end
      delivered&.add(item)
      resolved
    end
  end

  def item_value(item)
    item.decrypted_value
  rescue Encryptable::DecryptionError => e
    Rails.logger.error("[SessionContext] #{e.message}")
    nil
  end

  # A value that reaches the container inside an MCP header or env entry is
  # handed out as surely as one fetched with get_config_item, so it is audited
  # the same way and armed for the container's log filters before the file
  # carrying it is written.
  def record_reference_access(items)
    return if items.empty?

    items.each do |item|
      ConfigItemAccess.record!(config_item: item, session: session, user: session.user,
                               channel: ConfigItemAccess::CHANNEL_MCP_CONFIG)
    end
    return unless items.any?(&:secret?)
    return if Sessions::SecretRegistry.publish!(session, runtime: runtime, container: container_id)

    Rails.logger.warn("[SessionContext] session=#{session.id} redaction list not armed before the MCP config was written")
  end

  # Legacy context builders removed in Story 25.7.
  # Context generation now handled by SessionContextConstructor and ContextBuilders::*.

  # == Skill Resolution ==

  def resolve_skills
    ids = session.skill_ids
    return [] if ids.blank?

    skills = tenant_owned(Skill).where(id: ids).to_a
    found_ids = skills.map(&:id)
    missing = ids - found_ids

    missing.each { |id| Rails.logger.warn("[SessionContext] Skill #{id} not found, skipping") }
    skills
  end

  # == Asset Injection ==

  def inject_assets
    ids = session.input_asset_ids
    return if ids.blank?

    assets = tenant_owned(Asset).where(id: ids).includes(:versions).to_a
    missing = ids - assets.map(&:id)
    missing.each { |id| Rails.logger.warn("[SessionContext] Asset #{id} not found, skipping") }

    adapter = agent_adapter
    uid = adapter.container_uid

    assets.each do |asset|
      version = asset.latest_version
      unless version&.file
        Rails.logger.warn("[SessionContext] Asset '#{asset.name}' has no file, skipping")
        next
      end

      target_path = SafeRelativePath.join(Asset::CONTAINER_DIR, [ asset.folder.presence, asset.name ].compact.join("/"))
      unless target_path
        Rails.logger.warn("[SessionContext] Asset #{asset.id} has an unsafe path, skipping")
        next
      end

      url = container_accessible_url(version.file.url)

      download_file_to_container(url, target_path, uid)
    end
  end

  # == Repository Injection ==

  def inject_repositories
    # The session fails on what is listed here (AgentSessionStrategy::RepositoryCloneError),
    # so a failure from an earlier provisioning of the same session must not stay listed.
    session.change_jsonb!(:metadata) { |doc| doc.delete("failed_repos") } if session.metadata&.key?("failed_repos")

    ids = session.repository_ids
    return if ids.blank?

    # Ordered: an unordered `where` lets Postgres hand back rows in whatever order
    # it likes, which reshuffles the `repositories:` list sent to GitHub for the
    # group token and the order repositories clone in — a difference that shows up
    # as a test failing only on some runs.
    repos = tenant_owned(Repository).where(id: ids).order(:id).includes(:integration).to_a
    return if repos.empty?

    adapter = agent_adapter
    uid = adapter.container_uid

    # Resolve every checkout path ONCE, for the set, and persist it. Two
    # repositories named `api` — including two on different hosts — used to
    # resolve to the same directory and silently overwrite each other, and a
    # path recomputed later from a renamed remote no longer pointed at the
    # checkout. Everything downstream reads this map instead of recomputing.
    # `for_session`, not `resolve`: a session being re-provisioned keeps the
    # paths its existing checkouts are actually at, and only newly attached
    # repositories get a freshly resolved one.
    path_map = RepositoryWorkspacePath.for_session(session, repos)
    RepositoryWorkspacePath.persist!(session, path_map)

    repos.group_by(&:integration_id).each do |integration_id, group_repos|
      # Public repositories carry no integration: they are cloned anonymously,
      # so there is no token to mint and nothing to share across the group.
      if integration_id.nil?
        group_repos.each { |repo| clone_repository(repo, nil, nil, uid, path_map) }
        next
      end

      integration = group_repos.first.integration
      unless integration&.active?
        group_repos.each { |r| record_failed_repo(r, "Integration not active") }
        next
      end

      # Azure vends a short-lived credential per repository through the same
      # endpoint the in-container helper uses, so there is no group token to
      # mint and no per-repo fallback to fall back to.
      if integration.azure_devops?
        clone_azure_repositories(group_repos, uid, path_map)
        next
      end

      clone_with_git_helper(group_repos, uid, path_map)
    end
  end

  # GitHub and GitLab take the Azure path: a credential vended per repository
  # (narrowed to it, for a GitHub App) authenticates the clone through a header,
  # and the checkout is left with a clean remote and the credential helper for
  # the agent's own fetch and push. No token goes in the remote URL, where it
  # would sit in .git/config, in `ps` and in the Kubernetes exec query string.
  def clone_with_git_helper(group_repos, uid, path_map)
    setup = GitCredentials::SessionGitSetup.new(runtime: runtime, container_id: container_id, session: session)

    group_repos.each do |repo|
      result = setup.clone(repo, path_map[repo.id], uid)
      # Once more after a pause, as the anonymous path does: GitHub answers
      # "Repository not found" for a moment after an installation gains access.
      unless result[2].to_i.zero?
        sleep 2
        result = setup.clone(repo, path_map[repo.id], uid)
      end
      if result[2].to_i.zero?
        repo.update_column(:last_fetched_at, Time.current)
        Rails.logger.info("[SessionContext] Cloned repository: #{repo.full_name} → #{path_map[repo.id]}")
      else
        record_failed_repo(repo, "git clone exited with #{result[2]}: #{Array(result[1]).join.truncate(300)}")
      end
    rescue GitCredentials::Vendor::NotAuthorized => e
      record_failed_repo(repo, "Git credential unavailable: #{e.message}")
    rescue StandardError => e
      Rails.logger.error("[SessionContext] Clone failed for #{repo.full_name}: #{e.class}")
      record_failed_repo(repo, "Token generation failed: #{e.message}")
    end
  end

  # Each Azure clone resolves its own credential through
  # AzureDevops::GitCredentialService — the same authorization chain the
  # in-container helper goes through — and configures the helper in the fresh
  # checkout so the agent's own fetch and push keep working after the hour-long
  # Entra token behind this clone has expired.
  def clone_azure_repositories(group_repos, uid, path_map)
    setup = AzureDevops::SessionGitSetup.new(runtime: runtime, container_id: container_id, session: session)

    group_repos.each do |repo|
      target_path = path_map[repo.id]
      result = setup.clone(repo, target_path, uid)
      if result[2].to_i.zero?
        repo.update_column(:last_fetched_at, Time.current)
        Rails.logger.info("[SessionContext] Cloned Azure repository: #{repo.full_name} → #{target_path}")
      else
        record_failed_repo(repo, "git clone exited with #{result[2]}: #{Array(result[1]).join.truncate(300)}")
      end
    rescue AzureDevops::Error => e
      # One repository the connection cannot reach must not abort the others.
      record_failed_repo(repo, "Azure credential unavailable (#{e.code})")
    rescue StandardError => e
      Rails.logger.error("[SessionContext] Azure clone failed for #{repo.full_name}: #{e.message}")
      record_failed_repo(repo, e.message)
    end
  end

  def clone_repository(repo, integration, token, uid, path_map = nil)
    target_path = path_map&.dig(repo.id) || RepositoryWorkspacePath.for_repository(session, repo)
    2.times do |index|
      result = exec_clone_command(repo, integration, token, uid, target_path)
      exit_code = result[2]

      if exit_code.to_i.zero?
        repo.update_column(:last_fetched_at, Time.current)
        Rails.logger.info("[SessionContext] Cloned repository: #{repo.full_name} → #{target_path}")
        break
      end

      stderr = Array(result[1]).join
      raise "git clone exited with #{exit_code}: #{stderr}" if index == 1

      sleep 2
    end
  rescue => e
    Rails.logger.error("[SessionContext] Failed to clone #{repo.full_name}: #{e.message}")
    record_failed_repo(repo, e.message)
  end

  def exec_clone_command(repo, integration, token, uid, target_path)
    clone_url = build_clone_url(repo, integration, token)
    branch = Shellwords.escape(repo.source_branch)
    cmd = [ "sh", "-c", "git clone --depth=1 --branch=#{branch} #{clone_url} #{target_path} && chown -R #{uid}:#{uid} #{target_path} && #{GitCredentials::SafeDirectory.script(target_path, scope: :system)}" ]
    runtime.exec(container_id, cmd)
  end

  # Only public repositories reach this path; they clone with no credentials at
  # all. Their clone_url is validated by Repository to be the anonymous https url
  # of full_name on an allowlisted host.
  def build_clone_url(repo, _integration, _token)
    Shellwords.escape(repo.clone_url)
  end

  def record_failed_repo(repo, error)
    session.change_jsonb!(:metadata) do |doc|
      (doc["failed_repos"] ||= []) << { "id" => repo.id, "full_name" => repo.full_name, "error" => error.to_s.truncate(500) }
    end
  end

  # == Container File Operations ==

  # A runtime that returns false has swallowed the error (DockerRuntime rescues
  # StandardError). Without this log a failed write is completely silent and only
  # surfaces later as the agent behaving as if the file were never provisioned.
  def write_file(path, content, uid = 1001)
    return if path.blank?

    result = runtime.write_file(container_id, path, content, uid: uid.to_i, gid: uid.to_i)
    Rails.logger.error("[SessionContext] FAILED to write container file: #{path}") if result == false
    result
  end

  def download_file_to_container(url, target_path, uid)
    safe_dir = Shellwords.escape(File.dirname(target_path))
    safe_path = Shellwords.escape(target_path)
    safe_url = Shellwords.escape(url)

    cmd = [ "sh", "-c", "mkdir -p #{safe_dir} && curl -fsSL -o #{safe_path} #{safe_url} && chown #{uid}:#{uid} #{safe_path}" ]
    result = runtime.exec(container_id, cmd)
    exit_code = result[2]

    if exit_code.to_i.zero?
      Rails.logger.info("[SessionContext] Downloaded asset: #{target_path}")
    else
      stderr = Array(result[1]).join
      Rails.logger.error("[SessionContext] Failed to download asset to #{target_path}: exit=#{exit_code} #{stderr}")
    end
  end

  def container_accessible_url(url)
    ContainerAssetUrl.call(url, host: runtime.callback_url(:container_assets, session))
  end

  def read_file(path)
    return nil if path.blank?

    runtime.read_file(container_id, path)
  rescue StandardError => e
    Rails.logger.debug("[SessionContext] read_file(#{path}) failed: #{e.message}")
    nil
  end

  # == MCP Server Resolution ==

  # Combine internal Aixle MCP + resolved custom external servers.
  def build_all_servers(delivered: nil)
    effective_items = resolve_effective_config_items
    external = resolve_mcp_servers
                 .filter_map { |s| resolve_server_secrets(s, effective_items, delivered: delivered) }

    [ build_internal_mcp ] + external
  end

  # Secret VALUES to scrub from context.log (oauth-unification §7): every resolved
  # MCP header/env value (includes the injected OAuth bearer and the internal
  # aixle-tools X-Session-Key) plus the session mcp_key. Values only — KEYS and
  # server names stay so the log remains auditable.
  def collect_context_secrets(servers)
    values = servers.flat_map do |server|
      headers = server.respond_to?(:headers) ? (server.headers || {}).values : []
      env     = server.respond_to?(:env) ? (server.env || {}).values : []
      headers + env
    end
    (values + [ session.mcp_key ]).compact.map(&:to_s).reject(&:blank?)
  end

  # Build internal Aixle MCP server entry (always included in session containers)
  def build_internal_mcp
    OpenStruct.new(
      name: "aixle-tools",
      url: runtime.callback_url(:mcp, session),
      transport: "streamable-http",
      headers: { "X-Session-Key" => session.mcp_key }
    )
  end


  def resolve_mcp_servers
    ids = session.mcp_server_ids
    return [] if ids.blank?

    servers = tenant_owned(MCPServer).where(id: ids, enabled: true).to_a
    found_ids = servers.map(&:id)
    missing = ids - found_ids

    missing.each { |id| Rails.logger.warn("[SessionContext] MCPServer #{id} not found or disabled, skipping") }
    servers
  end

  def resolve_server_secrets(server, effective_items, delivered: nil)
    return proxied_server(server) if proxied?(server)

    if MCP::ToolLimit.limited?(session, server)
      Rails.logger.warn("[SessionContext] MCPServer #{server.id} has a tool limit and no MCP proxy is configured; left out")
      return nil
    end

    resolved_headers = (server.headers || {}).transform_values do |value|
      resolve_embedded_references(value, effective_items, delivered)
    end

    resolved_env = (server.env || {}).transform_values do |value|
      resolve_embedded_references(value, effective_items, delivered)
    end

    # OAuth injection (oauth-unification §4.4). No-op unless the server is an
    # OAuth server; a resolved token becomes an `Authorization: Bearer` header.
    inject_oauth_token!(server, resolved_headers)

    attrs = {
      name: server.name,
      url: server.url,
      transport: server.transport.to_s,
      headers: resolved_headers,
      env: resolved_env
    }

    # The adapters see this OpenStruct, never the record, so the two ways a launch
    # line can be stored have to be reconciled here — see MCPServer#launch_args.
    if server.transport_stdio?
      attrs[:command] = server.command_executable
      attrs[:args] = server.launch_args
    end

    OpenStruct.new(attrs)
  end

  # Every remote server goes through the MCP proxy where one is deployed
  # (Settings.mcp.proxy_url; docs/design/mcp-step-tool-allowlist.md §4.2), so its
  # credential never enters the container and its tool limit, if any, holds.
  def proxied?(server)
    !server.transport_stdio? && server.url.present? && ContainerRuntime::CallbackUrls.hosted(:mcp_proxy).present?
  end

  # The server keeps its name and transport, so the agent's tool names and
  # permission grants do not change; its address is the proxy's, and the session
  # key is its only credential. The OAuth token is still resolved here and
  # dropped: a dead per_user credential has to stop the launch at the preflight
  # (#inject_oauth_token!), not fail the agent's first call.
  def proxied_server(server)
    inject_oauth_token!(server, (server.headers || {}).dup)
    OpenStruct.new(
      name: server.name,
      url: "#{runtime.callback_url(:mcp_proxy, session)}/#{server.id}",
      transport: server.transport.to_s,
      headers: { MCP::SessionKey::HEADER => session.mcp_key },
      env: {}
    )
  end

  # Scope-aware OAuth injection (oauth-unification §4.4). Only OAuth servers are
  # considered (none/static ⇒ no-op); an explicit Authorization header is never
  # overwritten. On success injects a Bearer header resolved for the right
  # identity (per_user ⇒ session.user; shared ⇒ the server's scope owner).
  #
  # ReauthRequired is deliberately NOT rescued here: it must propagate to the
  # session-start preflight (§4.6) so we never silently launch a session with a
  # missing or dead per_user credential — the preflight surfaces a "Connect" CTA.
  # `respond_to?(:auth_type)` guards the internal aixle-tools OpenStruct entry.
  def inject_oauth_token!(server, headers)
    return unless server.respond_to?(:auth_type) && server.auth_type_oauth?
    return if headers.key?("Authorization") || headers.key?("authorization")

    token = Oauth::TokenService.access_token_for(server: server, user: session.user)
    headers["Authorization"] = "Bearer #{token}" if token.present?
  end

  # Write MCP config file respecting merge strategy
  def write_mcp_file(path, content, strategy, uid)
    case strategy
    when :merge_json
      existing_content = read_file(path)
      existing = existing_content.present? ? JSON.parse(existing_content) : {}
      new_data = JSON.parse(content)
      merged = existing.merge(new_data)
      write_file(path, merged.to_json, uid)
    when :append_toml
      append_toml(path, content, uid)
    else # :fresh
      write_file(path, content, uid)
    end
  rescue JSON::ParserError => e
    Rails.logger.warn("[SessionContext] Failed to parse existing file #{path}: #{e.message}, writing fresh")
    write_file(path, content, uid)
  end

  # Appending is a read-modify-write, and `read_file` answers nil both for "the
  # file is not there" and for "the read failed" — so the naive version wrote the
  # MCP block on its own whenever a container hiccup swallowed the read, silently
  # discarding everything the credential step had put in the same file. For Codex
  # that file is config.toml, which holds the trusted-project entry: the result
  # still parses, so the CLI starts and asks "Trust this folder?", and a
  # non_interactive session has nobody to answer (task #605).
  #
  # An existing file we could not read is therefore left alone. Losing MCP servers
  # surfaces as an agent reporting a missing tool; losing the trust entry surfaces
  # as a workflow step that never speaks again.
  def append_toml(path, content, uid)
    existing = read_file(path)

    if existing.nil?
      presence = file_presence(path)

      # Only positively established absence may be overwritten. A probe that
      # errored answers :unknown, and the transient failure that swallowed the
      # read is exactly the one likeliest to swallow the probe too — treating
      # that as "absent" would recreate the loss this guard exists to prevent.
      if presence != :absent
        Rails.logger.error(
          "[SessionContext] Skipped MCP append to #{path}: the file could not be read and its " \
          "existence could not be ruled out (probe: #{presence}); overwriting it would drop the " \
          "config already written there"
        )
        return false
      end
    end

    write_file(path, "#{existing}\n\n#{content}", uid)
  end

  # Tri-state on purpose — see append_toml. A boolean would have to fold "the
  # probe could not answer" into one of the two answers, and both foldings are
  # wrong: `false` overwrites a file that may exist, `true` blocks the very
  # first write on a container whose exec is merely slow to warm up.
  #
  # Absence is only established by `test -f` exiting 1 with a silent stderr,
  # which is what the shell itself reports for a path that is not there. Any
  # other exit code is the transport failing, not the file missing.
  #
  # @return [Symbol] :present, :absent or :unknown
  def file_presence(path)
    _stdout, stderr, exit_code = runtime.exec(
      container_id, [ "/bin/sh", "-c", "test -f #{Shellwords.escape(path)}" ], stdout: true, stderr: true
    )
    return :present if exit_code.to_i.zero?
    return :absent if exit_code.to_i == 1 && Array(stderr).join.strip.empty?

    :unknown
  rescue StandardError => e
    Rails.logger.warn("[SessionContext] file_presence(#{path}) probe failed: #{e.message}")
    :unknown
  end
end

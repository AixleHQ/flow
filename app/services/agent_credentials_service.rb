# frozen_string_literal: true

# Facade service for agent-specific credential operations
# Delegates to appropriate adapter based on agent type
class AgentCredentialsService
  class CredentialWriteError < StandardError
    attr_reader :details

    def initialize(details)
      @details = details
      super("Credential file write could not be verified: #{details[:path]}")
    end
  end

  ADAPTERS = {
    "claude_code" => Agents::ClaudeCodeAdapter,
    "cursor_cli" => Agents::CursorCliAdapter,
    "codex" => Agents::CodexAdapter,
    "antigravity_cli" => Agents::AntigravityCliAdapter,
    "grok" => Agents::GrokAdapter,
    "kiro_cli" => Agents::KiroCliAdapter,
    "copilot_cli" => Agents::CopilotCliAdapter,
    "opencode" => Agents::OpencodeAdapter
  }.freeze

  # For the sessions a retired runtime (AgentRuntime.retired) leaves behind.
  RETIRED_ADAPTERS = { "gemini_cli" => Agents::RetiredGeminiCliAdapter }.freeze

  attr_reader :adapter, :agent_type

  # `runtime` is the runtime of the session written into
  # (ContainerRuntime.for_session); without one, the hosted runtime.
  def initialize(agent_type, runtime: nil)
    @agent_type = agent_type
    @runtime = runtime
    adapter_class = ADAPTERS[agent_type] || RETIRED_ADAPTERS[agent_type]
    raise ArgumentError, "Unknown agent type: #{agent_type}" unless adapter_class

    @adapter = adapter_class.new
  end

  # Delegate core methods to adapter
  delegate :config_path, :home_dir, :auth_watch_path, :auth_required_keys,
           :auth_complete?, :extract_credentials, :generate_config, :config_files, to: :adapter

  # --- High-level operations ---

  # Extract credentials from a running container
  # @param container_id [String] Docker container ID
  # @return [Hash] extracted credentials
  def extract_from_container(container_id)
    content = read_container_file(container_id, config_path)
    return {} if content.blank?

    extract_credentials(content)
  end

  # Check if auth is complete in a running container
  # @param container_id [String] Docker container ID
  # @return [Boolean]
  def auth_complete_in_container?(container_id)
    content = read_container_file(container_id, config_path)
    return false if content.blank?

    auth_complete?(content)
  end

  # Write credentials to a running container
  # @param container_id [String] Docker container ID
  # @param credentials [Hash] credentials to write
  # @param workflow_config [Hash] the session's settings for the agent's
  #   config (SessionContextService#credential_workflow_config); the adapters
  #   that configure telemetry require its `:otel_endpoint`, nil for none
  def write_to_container(container_id, credentials, workflow_config)
    files = config_files(credentials, workflow_config)

    files.all? do |path, content|
      write_container_file(container_id, path, content)
    end
  end

  # Save credentials from container to database
  # @param user [User] user to save credentials for
  # @param company [Company] the company this credential is authenticated for —
  #   credentials are per company so vendor spend is billed to the right tenant
  # @param container_id [String] Docker container ID
  # @return [AgentCredential]
  def save_credentials_from_container(user, company, container_id)
    credentials = extract_from_container(container_id)
    raise "No credentials found in container" if credentials.blank?

    AgentCredential.from_artifacts(user.id, company&.id, agent_type, credentials)
  end

  # Load credentials from database and write to container
  # @param user [User] user to load credentials for
  # @param company [Company] the company whose credential to write — credentials are
  #   per company, so the container must never receive another tenant's tokens
  # @param container_id [String] Docker container ID
  # @param workflow_config [Hash] the session's settings for the agent's
  #   config, as for write_to_container
  def load_credentials_to_container(user, company, container_id, workflow_config)
    credential = AgentCredential.usable_for(user.id, company&.id).find_by(agent_type: agent_type)
    raise "No credentials found for #{agent_type}" unless credential

    write_to_container(container_id, credential.config_data, workflow_config)
    credential.touch(:last_used_at)
  end

  # --- Class methods ---

  class << self
    def for(agent_type, runtime: nil)
      new(agent_type, runtime: runtime)
    end

    def supported_agents
      ADAPTERS.keys
    end

    def supported?(agent_type)
      ADAPTERS.key?(agent_type)
    end
  end

  private

  def read_container_file(container_id, path)
    result = runtime.exec(container_id, [ "cat", path ])
    stdout = result[0]
    exit_code = result[2]

    return nil unless exit_code.to_i.zero?

    stdout.join
  rescue StandardError => e
    Rails.logger.error("Failed to read #{path} from container #{container_id}: #{e.message}")
    nil
  end

  def write_container_file(container_id, path, content)
    # As the agent's own user, not root: the runner gives the directories it creates under the
    # agent's home to the file's owner, so a root-owned file makes `~/.cursor` or `~/.claude`
    # root's, and the CLI cannot create its own state beside it (EACCES).
    ok = runtime.write_file(container_id, path, content, **adapter.credential_write_options(path))
    details = adapter.credential_file_metadata(runtime, container_id, path).merge(write_succeeded: !!ok)
    unless ok && details[:exists] && details[:size].to_i == content.to_s.bytesize
      Rails.logger.error("[AgentCredentials] Credential write verification failed: #{details.inspect}")
      raise CredentialWriteError, details
    end

    Rails.logger.info("[AgentCredentials] Credential write verified: #{details.inspect}")
    true
  rescue CredentialWriteError
    raise
  rescue StandardError => e
    Rails.logger.error("Failed to write #{path} to container #{container_id}: #{e.message}")
    raise
  end

  def runtime
    @runtime ||= ContainerRuntime.build
  end
end

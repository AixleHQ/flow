# frozen_string_literal: true

module Sessions
  # Publishes, into the running container, the list of session secrets its log filters
  # must remove.
  #
  # Redaction used to happen only where a log was collected (Sessions::SecretRedactor),
  # which means the bytes have to travel through this application to be cleaned — and
  # that, not storage cost, is why log collection needs a size cap at all. The filters
  # inside the container (docker/base/logger/aixle_redact.py and its JS twin) clean at
  # the point of writing instead; this is what tells them what to look for.
  #
  # The list is derived from `config_item_accesses` and `user_token_issuances`, so it holds
  # exactly the values this session has already been handed and nothing else. That is what makes writing it into
  # the container safe: it tells the container nothing the container did not ask for.
  # The file is written as root where the runtime can do that (Docker) — a Kubernetes
  # exec runs as the agent's own user, so there the agent owns it — and world-readable
  # because the pane filter runs as the agent's own user while the proxy runs as root.
  #
  # One base64-encoded value per line: a secret may contain newlines, and base64 keeps
  # one value on one line whatever it holds.
  class SecretRegistry
    LIST_PATH = "/var/log/mitm/redact.list"
    FILE_MODE = 0o644

    # `container:` names the container when the session does not record it yet —
    # while its context is still being assembled.
    def self.publish!(session, runtime: nil, container: nil)
      new(session, runtime: runtime, container: container).publish!
    end

    def initialize(session, runtime: nil, container: nil)
      @session = session
      @runtime = runtime
      @container = container
    end

    # True when the container is carrying a list that covers every secret this session
    # has been handed — including, deliberately, when there is no container: the logs
    # this protects are the ones written inside one.
    def publish!
      target = @container.presence || session&.container_id
      return true if session.nil? || target.blank?

      # Agents call get_config_item in parallel, milliseconds apart, and every publish
      # rewrites the whole list from the accesses it can see, through an exec that takes
      # seconds. Unserialized, a publish that saw fewer accesses could finish last and
      # drop a value the agent already had, which then reached the proxy log and the
      # transcript unmasked. Under the lock the last writer reads the accesses after
      # every earlier one was recorded, so the list it leaves covers them all.
      #
      # The lock is the connection's, not a transaction's: the write is a runtime
      # call, which is never made inside a transaction (ContainerRuntime::BaseRuntime).
      # On an external runner it is an op the runner's gateway could not see before
      # the transaction committed, so the write would wait for it until its deadline.
      with_session_lock do
        container_runtime.write_file(target, LIST_PATH, payload, mode: FILE_MODE, uid: 0, gid: 0)
      end
    rescue StandardError => e
      Rails.logger.warn("[SecretRegistry] session=#{session&.id} could not publish the redaction list: #{e.class}: #{e.message}")
      false
    end

    private

    attr_reader :session, :runtime

    # Serializes the publications of one session, across processes, with a
    # session-level advisory lock that is released however the block ends.
    def with_session_lock
      connection = ConfigItemAccess.connection
      connection.execute(lock_sql("pg_advisory_lock"))
      begin
        yield
      ensure
        connection.execute(lock_sql("pg_advisory_unlock"))
      end
    end

    def lock_sql(function)
      ActiveRecord::Base.sanitize_sql_array([ "SELECT #{function}(hashtextextended(?, 0))", "secret_registry:#{session.id}" ])
    end

    def payload
      values.map { |value| Base64.strict_encode64(value) }.join("\n") + "\n"
    end

    # Every secret handed out so far, not just the one being fetched: the file is
    # rewritten whole, so deriving it from the audit trail makes a republish idempotent
    # and lets it heal a container that missed an earlier write.
    def values
      config_item_values = ConfigItemAccess
                           .where(terminal_session_id: session.id, item_type: "secret")
                           .includes(:config_item)
                           .filter_map { |access| readable_value(access.config_item) }
      (config_item_values + UserTokenIssuance.token_values_for(session) +
        AwsOidcCredentialIssuance.secret_values_for(session) +
        GoogleCredentialIssuance.secret_values_for(session) +
        AzureCredentialIssuance.secret_values_for(session)).uniq
    end

    def readable_value(item)
      item&.decrypted_value.presence
    rescue Encryptable::DecryptionError
      nil
    end

    def container_runtime
      @container_runtime ||= runtime || ContainerRuntime.for_session(session)
    end
  end
end

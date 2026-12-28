# frozen_string_literal: true

require "base64"
require "shellwords"

module Sessions
  # Puts a suspended session's checkpoint back into the session that continues it, with
  # restore.sh, after the usual provisioning and before the CLI starts. Design:
  # docs/design/session-suspend-restore.md §5.
  #
  # Nothing here fails the session: whatever cannot be put back is left in
  # /workspace/.aixle-restore and named in the restore notice, and a conversation that
  # cannot be resumed starts fresh.
  class Restore
    SCRIPT = File.read(File.expand_path("restore.sh", __dir__)).freeze
    METADATA_KEY = "restore"
    LEFTOVERS_DIR = "/workspace/.aixle-restore"
    SCRIPT_TIMEOUT = 25.minutes.to_i
    DOWNLOAD_TIMEOUT = 20.minutes.to_i
    RESOURCES = {
      tool_ids: :tools, skill_ids: :skills, mcp_server_ids: :mcp_servers, input_asset_ids: :input_assets,
      repository_ids: :repositories, config_item_ids: :config_items, integration_ids: :integrations,
      tracker_ids: :trackers
    }.freeze

    # A session on a retired runtime goes on with the first one its owner's order can start.
    # With none connected it keeps its own, and the launch asks the owner to connect an agent.
    def self.runtime_for(session)
      return session.agent_type unless AgentRuntime.retired?(session.agent_type)

      Agents::RuntimeOrder.runtime_for(user_id: session.user_id, company_id: session.company_id) || session.agent_type
    end

    # The new session's configuration: the suspended one's, without what has since gone.
    def self.params_for(session)
      notes = []
      retired = AgentRuntime.retired?(session.agent_type)
      notes << "#{AgentRuntime.label_for(session.agent_type)} is no longer available, so another agent goes on with this session." if retired
      resources = RESOURCES.to_h do |param, association|
        kept, gone = available_split(session, association)
        gone.each { |record| notes << "#{record.class.model_name.human} \"#{record.try(:name) || record.id}\" is no longer available" }
        [ param, kept.map(&:id) ]
      end

      metadata = session.metadata.to_h.slice("aixle_builder", "page_id")
      metadata[METADATA_KEY] = { "notes" => notes } if notes.any?
      {
        mode: "interactive", requested_model: (session.requested_model unless retired),
        reasoning_effort: (session.reasoning_effort unless retired),
        session_config: session.session_config, runner_id: session.runner_id, mcp_tool_limits: session.mcp_tool_limits,
        restored_from_session_id: session.id, metadata: metadata,
        page_inputs: session.session_pages.to_h { |input| [ input.page_id, input.access.to_s ] }
      }.merge(resources).compact
    end

    # The ids of the suspended session's integrations that can still be attached: the set a
    # restored step's session keeps, in place of the one its workflow now links.
    def self.integration_ids_for(session)
      available_split(session, :integrations).first.map(&:id)
    end

    # The same for trackers: a restored step's session keeps the set the suspended one had.
    def self.tracker_ids_for(session)
      available_split(session, :trackers).first.map(&:id)
    end

    def self.available_split(session, association)
      restorable(session, association).partition { |record| available?(record) }
    end
    private_class_method :available_split

    # The integrations a restored session is given are the ones that can be attached. Those its
    # repositories brought along are derived again from the repositories.
    def self.restorable(session, association)
      records = session.public_send(association)
      return records unless association == :integrations

      records.select { |integration| Integration::ATTACHABLE_PROVIDERS.include?(integration.provider.to_s) }
    end

    def self.available?(record)
      return false if record.respond_to?(:archived_at) && record.archived_at.present?
      return false if record.respond_to?(:deleted_at) && record.deleted_at.present?
      return false if record.is_a?(Integration) && !record.active?
      return false if record.is_a?(ProjectTracker) && record.detached?

      true
    end

    def initialize(session:, container:, runtime:, adapter:)
      @session = session
      @container = container
      @runtime = runtime
      @adapter = adapter
    end

    # → the state recorded under metadata["restore"], which #launch reads
    def call
      checkpoint = @session.restored_from_session&.session_checkpoint
      return record!(resume: false, notes: [ "The saved files were no longer available, so nothing was restored." ]) unless checkpoint

      url = Uploads::ContainerTransfer.get_url(checkpoint.archive, expires_in: 1.hour.to_i,
                                                                   host: @runtime.callback_url(:container_assets, @session))
      return record!(resume: false, notes: [ "The saved files could not be fetched, so nothing was restored." ]) if url.blank?

      stdout, stderr, code = @runtime.exec(@container, [ "/bin/bash", "-c", SCRIPT, "aixle-restore", *arguments(url, checkpoint) ],
                                           stdout: true, stderr: true, timeout: SCRIPT_TIMEOUT + 60)
      lines = Array(stdout).join.lines.map { |line| line.chomp.split("\t", -1) }
      unless code.to_i.zero?
        Rails.logger.warn("[Restore] session=#{@session.id} restore script exited #{code}: #{Array(stderr).join.strip.truncate(300)}")
        return record!(resume: false, notes: [ "The saved files could not be unpacked (#{lines.flatten.first || "exit #{code}"}), so nothing was restored." ])
      end

      conversation = lines.any? { |fields| fields.first == "CONVERSATION_OK" }
      record!(resume: resume?(checkpoint, conversation), conversation_id: checkpoint.conversation_id,
              notes: notes_for(checkpoint, lines, conversation))
    end

    # The command the CLI starts with: the resumed conversation, or a fresh one.
    def self.launch_command(session, adapter, mode:, model:, effort:)
      state = session.metadata.to_h[METADATA_KEY].to_h
      resumed = adapter.resume_command(state["conversation_id"], mode: mode, model: model, effort: effort) if state["resume"]
      resumed || adapter.session_command(mode: mode, model: model, effort: effort)
    end

    # The id of the conversation a restored session goes on with, or nil for a fresh one.
    def self.resume_id(session)
      state = session.metadata.to_h[METADATA_KEY].to_h
      state["conversation_id"].presence if state["resume"]
    end

    private

    # The bridge goes on with a conversation over the protocol (or Claude Code's --resume),
    # so a chat-interface session needs no resume arguments from the adapter.
    def resume?(checkpoint, conversation)
      conversation && checkpoint.conversation_id.present? && (@session.chat_interface? || @adapter.resumable?) &&
        checkpoint.cli_version.present? && checkpoint.cli_version == current_cli_version
    end

    def current_cli_version
      AgentRuntime.fetch(@session.agent_type).cli_version
    rescue StandardError
      nil
    end

    def notes_for(checkpoint, lines, conversation)
      notes = Array(@session.metadata.to_h.dig(METADATA_KEY, "notes"))
      notes << "Files under /workspace other than the repositories were not saved: the archive was too large." unless checkpoint.workspace_included?
      if conversation && !resume?(checkpoint, conversation)
        origin = @session.restored_from_session.agent_type
        changed = " (the agent CLI changed from #{checkpoint.cli_version} to #{current_cli_version})" if origin == @session.agent_type && checkpoint.cli_version != current_cli_version
        notes << "The earlier conversation could not be resumed#{changed}. Its files are in #{@adapter.home_dir} as the CLI keeps them " \
                 "(#{AgentCredentialsService.for(origin).adapter.conversation_paths.join(', ')})."
      end
      notes << "The earlier conversation was not saved." unless conversation
      lines.select { |fields| fields.first == "REPO" && fields[2] != "ok" }.each do |_tag, id, status, branch, sha|
        repo = checkpoint.repos.find { |entry| entry["repository_id"].to_s == id }.to_h
        notes << repo_note(repo["path"] || "repository #{id}", status, id, head: repo["head_sha"], now: [ branch, sha ])
      end
      notes.compact
    end

    def repo_note(path, status, id, head:, now:)
      case status
      when "missing" then "#{path} was not cloned for this session, so its saved work was not put back."
      when "bundle_failed" then "Unpushed commits of #{path} could not be put back; they are in #{LEFTOVERS_DIR}/#{id}.bundle."
      when "patch_failed" then "Uncommitted changes of #{path} could not be applied; they are in #{LEFTOVERS_DIR}/#{id}.patch."
      when "head_missing"
        "Commit #{head.to_s.first(7)}, checked out in #{path}, could not be found, so it and the work committed on it " \
          "were not put back.#{" The repository is now #{checkout_state(*now)}." if now.last.present?}"
      when "untracked_failed" then "Untracked files of #{path} could not all be put back."
      end
    end

    def checkout_state(branch, sha)
      branch.present? ? "on branch #{branch} at #{sha}" : "at #{sha}, with a detached HEAD"
    end

    def record!(resume:, notes:, conversation_id: nil)
      state = { "resume" => resume, "conversation_id" => conversation_id, "notes" => notes }.compact
      @session.change_jsonb!(:metadata) { |doc| doc[METADATA_KEY] = state }
      append_notice(notes)
      state
    end

    def append_notice(notes)
      path = @adapter.context_file_path
      return if path.blank?

      origin = @session.restored_from_session
      text = +"\n\n## This session was restored\n\n"
      text << "It continues session ##{origin&.id}, suspended #{origin&.suspended_at&.utc&.strftime('%Y-%m-%d %H:%M UTC')}. "
      text << "The files under /workspace and the repositories' branches and changes were put back" \
              "#{', except what is listed below' if notes.any?}. "
      text << "Processes that were running are gone, and anything installed or written outside /workspace "
      text << "(global packages, caches, /tmp) was not kept: install dependencies again before relying on them.\n"
      notes.each { |note| text << "\n- #{note}" }
      encoded = Base64.strict_encode64(text)
      @runtime.exec(@container, [ "/bin/sh", "-c", "echo #{encoded} | base64 -d >> #{Shellwords.escape(path)}" ])
    rescue StandardError => e
      Rails.logger.warn("[Restore] session=#{@session.id} could not write the restore notice: #{e.message}")
    end

    def arguments(url, checkpoint)
      [
        "--url", url, "--download-timeout", DOWNLOAD_TIMEOUT,
        "--workspace", Checkpoint::WORKSPACE, "--home", @adapter.home_dir, "--leftovers", LEFTOVERS_DIR,
        *checkpoint.repos.flat_map do |repo|
          [ "--repo", repo["repository_id"], repo["path"], repo["branch"], repo["head_sha"], repo["on_remote"] ]
        end
      ].map(&:to_s)
    end
  end
end

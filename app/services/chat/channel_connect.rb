# frozen_string_literal: true

module Chat
  # `@<bot> connect <code>` in the channel a code names connects that channel
  # to the company that asked for it (docs/design/shared-chat-workspaces.md §8.2–8.3).
  #
  # Every refusal gets the same answer, shown only to whoever posted it where the
  # messenger allows, so nobody in the channel learns which companies exist and a
  # stream of bad codes is no noise; the person who asked for the code sees the
  # reason on the code itself in Aixle. Only a connection is announced to all.
  module ChannelConnect
    # Only the bare word or the word and a code: "connect the repo to staging" is
    # a request for a workflow, not for this.
    REQUEST = /\A\/?connect(?:\s+#{ChatConnectCode::PREFIX}\S*)?\s*\z/i
    UNUSABLE = "This code is not valid here or has expired. Request a new one in Aixle."
    DIRECT = "Post the code in the channel you want to connect, not in a direct chat."

    Outcome = Data.define(:code, :connection, :binding, :already_connected)

    module_function

    def request?(event)
      event.data.to_h["text"].to_s.strip.match?(REQUEST)
    end

    # True once answered.
    def call(event)
      provider = Chat.provider_for(event)
      return false if provider.nil?

      code = ChatConnectCode.extract(event.data.to_h["text"])
      return answer(provider, event, hint(provider)) if code.nil?

      if event.data.to_h.dig("conversation", "type") == "direct"
        refuse!(code, "Posted in a direct chat, not in a channel")
        return answer(provider, event, DIRECT)
      end

      outcome = redeem(provider, event, code)
      return answer(provider, event, UNUSABLE) if outcome.nil?

      message_id = provider.reply(event, confirmation(provider, event, outcome))
      record_confirmation(provider, event, outcome, message_id)
      true
    rescue StandardError => e
      Rails.logger.error("[Chat::ChannelConnect] event ##{event&.id}: #{e.class}: #{e.message}")
      false
    end

    def redeem(provider, event, code)
      ChatConnectCode.transaction do
        record = ChatConnectCode.lock.find_by(code_digest: ChatConnectCode.digest(code))
        reason = refusal(record, provider)
        if reason
          record&.update!(failure_reason: reason) unless record&.redeemed_at
          next nil
        end

        integration = company_install(event, record)
        mismatch = integration && record.workspace_mismatch(integration)
        if mismatch
          record.update!(failure_reason: mismatch)
          next nil
        end
        if integration&.project_id && integration.project_id != record.project_id
          record.update!(failure_reason: "Posted in a workspace connected for another project")
          next nil
        end

        conversation = integration && provider.conversation_for(event, integration)
        if conversation.nil?
          record.update!(failure_reason: "Posted in a workspace this company has not connected")
          next nil
        end
        mismatch = record.channel_mismatch(conversation)
        if mismatch
          record.update!(failure_reason: mismatch)
          next nil
        end
        clash = scope_clash(conversation, record.company_id, integration.project_id)
        if clash
          record.update!(failure_reason: clash)
          next nil
        end

        connect(record, conversation, event, provider, integration)
      end
    end

    def refusal(record, provider)
      return "unknown" if record.nil?
      return "Already used" if record.redeemed_at
      return "Expired" if record.expires_at <= Time.current
      return "Posted in #{provider.label}, but the code is for #{Chat.provider(record.provider)&.label}" if record.provider != provider.key

      nil
    end

    # The code's company's own install of the workspace the message came from.
    # A company may hold several installs of one workspace (one per project, plus
    # at most one company-wide), so the install the code names wins, then one
    # scoped to the code's project, then the company-wide one. Any of them lets
    # the mismatch checks speak when none fits.
    def company_install(event, record)
      heard_by = Integration.find_by(id: event.data.to_h["integration_id"])
      return nil if heard_by.nil?

      peers = heard_by.chat_peers.active.where(company_id: record.company_id)
      peers.find_by(id: record.integration_id) ||
        peers.find_by(project_id: record.project_id) ||
        peers.company_wide.first ||
        peers.order(:id).first
    end

    # Why a project-scoped connection can't join a company-wide one (or the
    # reverse) on the same channel, or nil when there is no clash: the two would
    # double-serve the project (docs/design/shared-chat-workspaces.md §8.2).
    def scope_clash(conversation, company_id, project_id)
      siblings = ChatChannelConnection.where(chat_conversation_id: conversation.id, company_id: company_id)
      if project_id.nil? && siblings.where.not(project_id: nil).exists?
        "This channel is already connected to this company for a project"
      elsif project_id.present? && siblings.company_wide.exists?
        "This channel is already connected to this company for the whole company"
      end
    end

    def connect(record, conversation, event, provider, integration)
      # The code names a renamed General channel as people in Teams see it.
      conversation.update!(name: record.channel_name) if conversation.unnamed_general?
      actor = event.data.to_h["actor"].to_h
      # A project-scoped install binds the channel to its project; a company-wide
      # install binds it company-wide (docs/design/shared-chat-workspaces.md §8.2).
      connection = ChatChannelConnection.find_or_initialize_by(chat_conversation: conversation,
                                                               company_id: record.company_id, project_id: integration.project_id)
      already = connection.persisted?
      unless already
        connection.assign_attributes(requested_by: record.requested_by, posted_by_external_id: actor["id"],
                                     posted_by_name: provider.person_name(integration, actor))
        connection.save!
      end
      binding = bind_trigger(record, conversation)
      record.update!(redeemed_at: Time.current, chat_channel_connection: connection, failure_reason: nil)
      Outcome.new(code: record, connection: connection, binding: binding, already_connected: already)
    end

    # A code asked for on behalf of one trigger points that trigger at the
    # channel. Switching it on stays its owner's call.
    def bind_trigger(record, conversation)
      binding = record.trigger_binding
      return nil unless binding&.chat? && binding.project&.company_id == record.company_id &&
                        binding.chat_provider == conversation.provider

      binding.update(chat_conversation: conversation) ? binding : nil
    end

    def record_confirmation(provider, event, outcome, message_id)
      return if message_id.nil? || outcome.already_connected

      outcome.connection.update_columns(confirmation_message_id: message_id,
                                        confirmation_url: provider.permalink(event, message_id))
      ChatMessage.record!(conversation: outcome.connection.chat_conversation, message_id: message_id,
                          company_id: outcome.connection.company_id)
    end

    def refuse!(code, reason)
      ChatConnectCode.where(code_digest: ChatConnectCode.digest(code), redeemed_at: nil).update_all(failure_reason: reason)
    end

    def answer(provider, event, text)
      provider.reply_privately(event, text)
      true
    end

    def hint(provider)
      "To connect this channel, request a code in Aixle (Integrations → #{provider.label} → Connect a channel, " \
        "or from a chat trigger), then post it here."
    end

    # Names the company and what starts it, and nobody: the channel may hold
    # guests and other organizations, and the trace is the company. A channel
    # bound to one project says so without naming the project, for the same reason.
    def confirmation(provider, event, outcome)
      company = provider.strong(outcome.code.company.name)
      project_bound = outcome.connection.project_id.present?
      place = project_bound ? "a project of #{company}" : company
      first = outcome.already_connected ? "This channel was already connected to #{place}." : "This channel is now connected to #{place}."
      [ first, purpose(provider, event, outcome, project_bound ? "its" : "#{company}'s") ].join("\n")
    end

    def purpose(provider, event, outcome, owner)
      binding = outcome.binding
      return "#{owner.upcase_first} workflows can post here." if binding.nil?

      command = Chat::HelpCatalog.command(binding)
      asked = command ? "#{provider.bot_mention(event)} #{provider.escape(command)}" : "a mention of #{provider.bot_mention(event)}"
      "#{asked} here starts one of #{owner} workflows."
    end
  end
end

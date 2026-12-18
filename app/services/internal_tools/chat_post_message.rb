# frozen_string_literal: true

module InternalTools
  # Platform tool: send a message to Slack or Microsoft Teams
  # (docs/design/teams-integration.md §8.3). One tool for both, so a workflow
  # reads the same whichever messenger started it: text is Markdown, each
  # messenger's rich layout has its own argument, and files arrive natively.
  class ChatPostMessage < Base
    include Concerns::ChatContext
    include Concerns::SlackContext
    include Concerns::ToolFiles

    tool do
      display_name "Chat Post Message"
      description "Send a message to Slack or Microsoft Teams. `text` is Markdown; `slack_blocks` (Block Kit) or `adaptive_card` (Teams) add rich layout; `files` attach files, each entry setting EXACTLY ONE source: `content` (inline text, needs `filename`), `file_path` (a path in the running container, any type), or `asset_id` (a project asset). At least one of text/slack_blocks/adaptive_card/files is required. `mentions` (user ids from chat_read_thread) and `mention_thread_starter` mention people so they are notified. Omit provider/conversation/thread to answer in the thread the run was started from; `new_thread: true` starts a new thread in that channel instead. Returns JSON {provider, conversation, thread, message_id}; chat_update_message and chat_delete_message take that message_id."
      tags :messaging, :chat
      requires_integration :chat
      input_schema({
        type: "object",
        required: [],
        properties: {
          integration_id: Concerns::ChatContext::INTEGRATION_ID_SCHEMA,
          provider: {
            type: "string", enum: %w[slack teams],
            description: "slack or teams. Defaults to the messenger this run was started from, or the only one connected."
          },
          conversation: {
            type: "string",
            description: "Where: a Slack channel id, or a Teams conversation (\"Team/Channel\", a channel name, or its id). " \
                         "Defaults to the conversation this run was started from."
          },
          thread: {
            type: "string",
            description: "The thread: a Slack thread ts or a Teams thread (root message) id. Defaults to the thread " \
                         "this run was started from, in that conversation."
          },
          new_thread: { type: "boolean", description: "Start a new thread in the channel instead of answering in one." },
          text: { type: "string", description: "Message text in Markdown." },
          mentions: Concerns::ChatContext::MENTIONS_SCHEMA,
          mention_thread_starter: Concerns::ChatContext::MENTION_THREAD_STARTER_SCHEMA,
          slack_blocks: { type: "array", items: { type: "object" }, description: Concerns::SlackContext::BLOCK_KIT_GUIDE },
          adaptive_card: { type: "object", description: Concerns::ChatContext::ADAPTIVE_CARD_GUIDE },
          files: {
            type: "array",
            items: {
              type: "object",
              properties: {
                title: { type: "string", description: "Optional display title (defaults to filename)" },
                filename: { type: "string", description: "File name. Required with `content`." },
                content: { type: "string", description: "Inline text content. Source option 1 of 3." },
                file_path: { type: "string", description: "Path inside the running container. Source option 2 of 3." },
                asset_id: { type: "integer", description: "A project asset's id. Source option 3 of 3." }
              }
            },
            description: "Files to attach. In a Teams channel they need the organization's file access; " \
                         "without it, and in Teams group chats, they are shared as links to project assets."
          }
        }
      })
    end

    def execute
      provider, provider_error = chat_provider
      return provider_error if provider_error

      mismatch = wrong_payload(provider)
      return mismatch if mismatch

      files, file_error = build_files
      return file_error if file_error

      provider == "teams" ? post_to_teams(files) : post_to_slack(files)
    end

    private

    def post_to_slack(files)
      blocks, blocks_error = build_blocks(params[:slack_blocks])
      return blocks_error if blocks_error

      blocks = blocks.presence || slack_markdown_blocks(params[:text])
      return error("Provide `text`, `slack_blocks` and/or `files`") if params[:text].blank? && blocks.empty? && files.empty?

      integration, channel, target_error = resolve_slack_target(params[:conversation])
      return target_error if target_error

      thread = slack_thread(channel)
      mentioned, mention_error = mention_ids(SLACK_USER_ID, "Slack") do
        slack_thread_starter(integration, channel, thread)
      end
      return mention_error if mention_error

      tags = mentioned.map { |id| "<@#{id}>" }
      if tags.any? && blocks.any?
        return error("`slack_blocks` is capped at #{MAX_BLOCKS - 1} blocks with mentions") if blocks.size >= MAX_BLOCKS

        blocks = [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => tags.join(" ") } }, *blocks ]
      end
      result, call_error = slack_call do
        Slack::Notifier.post(integration: integration, channel: channel, text: with_mentions(params[:text], tags).presence,
                             blocks: blocks.presence, files: files.presence, thread_ts: thread, raise_unsent: true)
      end
      return call_error if call_error
      return error("Failed to send to Slack") if result.nil?

      conversation = slack_conversation(integration, channel)
      remember_message(conversation, result.ts)
      return error("Partially sent to #{channel} (ts #{result.ts}) — #{result.error_message}") unless result.ok?

      warning = unheard_warning(unheard_buttons(blocks, conversation))
      success({ provider: "slack", conversation: channel, thread: thread || result.ts, message_id: result.ts,
                warning: warning }.compact.to_json)
    end

    def slack_thread(channel)
      return nil if params[:new_thread]

      params[:thread].presence || (slack_context["thread_ts"] if channel == slack_context["channel"])
    end

    def slack_thread_starter(integration, channel, thread)
      return [ nil, unstarted_thread ] if thread.blank?

      starter = origin_thread_starter("slack", channel, thread)
      return [ starter, nil ] if starter

      response, call_error = slack_call(read: true) do
        Slack::Client.conversation_replies(token: slack_bot_token(integration), channel: channel, ts: thread, limit: 1)
      end
      return [ nil, call_error ] if call_error

      root = Array(response["messages"]).first.to_h
      root["user"].present? && root["bot_id"].blank? ? [ root["user"], nil ] : [ nil, no_thread_starter ]
    end

    def post_to_teams(files)
      card, card_error = adaptive_card
      return card_error if card_error
      if params[:text].blank? && card.nil? && files.empty?
        return error("Provide `text`, `adaptive_card` and/or `files`")
      end

      conversation, target_error = teams_target
      return target_error if target_error

      thread = params[:new_thread] ? nil : teams_thread(conversation)
      mentions, mention_error = teams_mentions(conversation, thread)
      return mention_error if mention_error

      text = with_mentions(params[:text], mentions.map(&:tag))
      if text.present? || card
        posted = Teams::Messages.post(conversation, thread_id: thread, new_thread: params[:new_thread],
                                                    text: text, card: card, mentions: mentions)
        remember_message(conversation, posted&.message_id)
      end
      if files.any?
        sent = Teams::FileSender.deliver(conversation, thread_id: posted&.thread_id || thread, files: files, project: project,
                                                       user: session&.user, origin_conversation: chat_origin.dig("conversation", "id"))
      end
      success({ provider: "teams", conversation: conversation.external_id, thread: posted&.thread_id || thread,
                message_id: posted&.message_id, files: sent }.compact.to_json)
    rescue Teams::Error => e
      teams_failure(e)
    end

    # → [[Teams::Messages::Mention], error]. Each person is looked up in the conversation's
    # roster, which gives the name Teams shows and keeps out anyone who is not in it.
    def teams_mentions(conversation, thread)
      ids, ids_error = mention_ids(ENTRA_OBJECT_ID, "Teams") { teams_thread_starter(conversation, thread) }
      return [ nil, ids_error ] if ids_error

      found = ids.index_with { |id| Teams::Messages.member(conversation, id) }
      outside = found.filter_map { |id, mention| id if mention.nil? }
      return [ nil, error("Not in this conversation, so not mentioned: #{outside.join(', ')}") ] if outside.any?

      [ found.values, nil ]
    end

    def teams_thread_starter(conversation, thread)
      unless conversation.channel?
        origin = chat_origin
        sender = origin.dig("actor", "id") if origin["provider"] == "teams" && origin.dig("conversation", "id") == conversation.external_id
        return [ sender, nil ] if sender.present?

        return [ nil, error("A Teams chat has no threads, and this run did not start in it: name who to mention in `mentions`") ]
      end
      return [ nil, unstarted_thread ] if thread.blank?

      starter = origin_thread_starter("teams", conversation.external_id, thread) ||
                Teams::Messages.thread_author(conversation, thread_id: thread)
      starter.present? ? [ starter, nil ] : [ nil, no_thread_starter ]
    end
  end
end

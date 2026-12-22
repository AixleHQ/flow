# frozen_string_literal: true

module Chat
  # Slack behind the messaging port: its Events API payload in, the `chat.message`
  # contract out (docs/design/teams-integration.md §7.3), and the existing Slack
  # services for everything said back.
  module SlackProvider
    KEY = "slack"
    LABEL = "Slack"

    # Slack sends message text in its own markup: these three characters arrive
    # as entities, and a mention as <@U…> or <@U…|name>.
    ENTITIES = { "&amp;" => "&", "&lt;" => "<", "&gt;" => ">" }.freeze
    MENTION = /<@[A-Z0-9]+>/i
    HELP_COMMAND = %r{\A/help\z}i

    module_function

    def key = KEY
    def label = LABEL

    def normalize(endpoint, payload)
      return normalize_action(endpoint, payload) if payload["type"] == "block_actions"

      event = payload["event"]
      return nil unless event.is_a?(Hash)

      kind = event["type"].to_s
      # The same mention also arrives as a plain `message` event; acting on
      # `app_mention` alone answers each mention once and ignores everything else.
      return nil unless kind == "app_mention"
      return nil if event["bot_id"].present?

      integration_id = endpoint.config.to_h["integration_id"]
      thread_ts = event["thread_ts"].presence || event["ts"]
      {
        event_type: Chat::EVENT_TYPE,
        subject: event["channel"],
        data: {
          "provider" => KEY,
          "workspace" => { "id" => payload["team_id"] }.compact.presence,
          "conversation" => { "id" => event["channel"], "type" => "channel" }.compact,
          "thread_id" => thread_ts,
          "message_id" => event["ts"],
          "actor" => { "id" => event["user"] }.compact.presence,
          "slack_event_type" => kind,
          "channel" => event["channel"],
          "user" => event["user"],
          # Trigger conditions match the request as the person typed it; the run
          # is handed Slack's own text.
          "text" => request_text(event["text"], bot_user_id(integration_id)),
          "raw_text" => event["text"],
          "team" => payload["team_id"],
          "ts" => event["ts"],
          "thread_ts" => thread_ts,
          "files" => normalize_files(event["files"]),
          "integration_id" => integration_id,
          "url" => message_url(event["channel"], event["ts"], event["thread_ts"])
        }.compact
      }
    end

    # A click on a button in a message: Slack sends one action per click. Clicks
    # in a modal or the app's Home tab have no message, so nothing can route them.
    # `message` is what the click was on, for redrawing it; it is not event data.
    def normalize_action(endpoint, payload)
      action = Array(payload["actions"]).first
      container = payload["container"].to_h
      return nil unless action.is_a?(Hash) && action["action_id"].present? && container["type"] == "message"

      channel = container["channel_id"].presence || payload.dig("channel", "id")
      message_ts = container["message_ts"].presence || payload.dig("message", "ts")
      return nil if channel.blank? || message_ts.blank?

      team = payload.dig("team", "id")
      user = payload.dig("user", "id")
      reply_to = container["thread_ts"].presence || payload.dig("message", "thread_ts")
      thread_ts = reply_to || message_ts
      {
        event_type: Chat::ACTION_EVENT_TYPE,
        subject: channel,
        message: payload["message"].to_h,
        data: {
          "provider" => KEY,
          "workspace" => { "id" => team }.compact.presence,
          "conversation" => { "id" => channel, "type" => "channel" },
          "thread_id" => thread_ts,
          "message_id" => message_ts,
          "actor" => { "id" => user }.compact.presence,
          "aixle_user_id" => user.present? && team.present? ? Slack::Sender.user(team, user)&.id : nil,
          "action" => {
            "id" => action["action_id"], "block_id" => action["block_id"], "value" => action["value"],
            "label" => action.dig("text", "text"), "clicked_at" => action["action_ts"]
          }.compact,
          "slack_event_type" => "block_actions",
          "channel" => channel,
          "user" => user,
          "team" => team,
          "ts" => message_ts,
          "thread_ts" => thread_ts,
          "in_thread" => reply_to.present? && reply_to != message_ts,
          "integration_id" => endpoint.config.to_h["integration_id"],
          "url" => message_url(channel, message_ts, reply_to)
        }.compact
      }
    end

    # slack.com resolves the workspace from the channel, so the link needs neither
    # the workspace domain nor a chat.getPermalink call. A reply without its
    # thread_ts opens the channel instead of the thread.
    def message_url(channel, ts, thread_ts = nil)
      return nil if channel.blank? || ts.blank?

      url = "https://slack.com/archives/#{channel}/p#{ts.delete('.')}"
      return url if thread_ts.blank? || thread_ts == ts

      "#{url}?#{URI.encode_www_form(thread_ts: thread_ts, cid: channel)}"
    end

    def help_request?(event)
      event.data.to_h["text"].to_s.gsub(MENTION, "").strip.match?(HELP_COMMAND)
    end

    def answer_help(event)
      Slack::HelpResponder.call(event)
    end

    def report_failure(run)
      Slack::RunFailureNotifier.call(run)
    end

    def post_status_card(event, status) = Slack::StatusCard.post(event, status)

    def update_status_card(event, message_id, status) = Slack::StatusCard.update(event, message_id, status)

    def run_context(event)
      data = event.data.to_h
      { "chat" => data.slice("provider", "integration_id", "conversation", "thread_id", "message_id", "actor", "url",
                             "action", "aixle_user_id", "origin")
                      .merge("workspace_id" => data.dig("workspace", "id"), "text" => data["raw_text"] || data["text"])
                      .compact_blank }
    end

    # Only the person who clicked sees it, where they clicked: in the thread
    # when the message is a reply, else in the channel.
    def answer_click(event, text)
      data = event.data.to_h
      integration = install_for(event)
      return nil if integration.nil? || data["user"].blank?

      Slack::Client.post_ephemeral(token: integration.credentials_data["bot_token"], channel: data["channel"],
                                   user: data["user"], text: text, thread_ts: (data["thread_ts"] if data["in_thread"]))
    rescue Slack::Client::Error => e
      Rails.logger.warn("[Chat::SlackProvider] click answer failed: #{e.message}")
      nil
    end

    # A link button opens its page in the browser; Slack reports the click all the same.
    def link_button?(message, action)
      element = Array(message.to_h["blocks"]).flat_map { |block| Array(block.to_h["elements"]) }
                                             .find { |el| el.to_h["action_id"] == action.to_h["id"] }
      element.to_h["url"].present?
    end

    # Redraws the message with the decided button block replaced by who decided
    # what, so nobody clicks it again and the channel sees the outcome.
    def record_decision(event, message, decision)
      data = event.data.to_h
      integration = install_for(event)
      blocks = Array(message.to_h["blocks"])
      block_id = data.dig("action", "block_id")
      return nil if integration.nil? || blocks.empty? || block_id.blank?

      line = "#{mention(data['actor'])} chose *#{escape(decision['label'] || decision['action'])}*"
      line += " · <#{decision['url']}|run ##{decision['run_id']}>" if decision["url"] && decision["run_id"]
      redrawn = blocks.map do |block|
        block.to_h["block_id"] == block_id ? { "type" => "context", "elements" => [ { "type" => "mrkdwn", "text" => line } ] } : block
      end
      Slack::Client.update_message(token: integration.credentials_data["bot_token"], channel: data["channel"],
                                   ts: data["message_id"], text: message.to_h["text"].presence, blocks: redrawn)
    rescue Slack::Client::Error => e
      Rails.logger.warn("[Chat::SlackProvider] could not close the buttons: #{e.message}")
      nil
    end

    def account_link_url(event)
      data = event.data.to_h
      integration = install_for(event)
      return nil if integration.nil? || data["user"].blank?

      Slack::AccountLink.url_for(integration: integration, team_id: data["team"], user_id: data["user"])
    end

    def link(url, label) = "<#{url}|#{escape(label)}>"

    # How a reply names the person who sent the message.
    def mention(actor)
      id = actor.to_h["id"]
      id.present? ? "<@#{id}>" : nil
    end

    # Each project a company-wide message fans out to gets its own copy of the
    # files, through an install of that project's company. Nil when there is no
    # such install, so the caller falls back to whatever the event already names.
    def scrub(data) = data

    def private_request?(_event) = false

    def answer_private(_event) = false

    def command?(_event) = false

    def answer_command(_event) = false

    def scrub_payload(payload) = payload

    def ingest_files(event, project)
      data = event.data.to_h
      integration = TenantScope.owned(Integration, project: project).find_by(id: data["integration_id"])
      return nil if integration.nil?

      Slack::FileIngestor.new(integration: integration, project: project).ingest(data["files"])
    end

    # The connect flow's answer, in the thread it was asked in. The posted
    # message's ts, or nil when nothing reached Slack.
    def reply(event, text)
      data = event.data.to_h
      Slack::Notifier.post(integration: install_for(event), channel: data["channel"], text: text,
                           thread_ts: data["thread_ts"].presence || data["ts"])&.ts
    end

    def permalink(event, message_id)
      integration = install_for(event)
      return nil if integration.nil? || message_id.blank?

      Slack::Client.permalink(token: integration.credentials_data["bot_token"], channel: event.data.to_h["channel"],
                              message_ts: message_id)["permalink"]
    rescue Slack::Client::Error
      nil
    end

    # Only the person who posted sees it.
    def reply_privately(event, text)
      data = event.data.to_h
      integration = install_for(event)
      return nil if integration.nil? || data["user"].blank?

      Slack::Client.post_ephemeral(token: integration.credentials_data["bot_token"], channel: data["channel"],
                                   user: data["user"], text: text, thread_ts: data["thread_ts"].presence || data["ts"])
    rescue Slack::Client::Error => e
      Rails.logger.warn("[Chat::SlackProvider] private reply failed: #{e.message}")
      nil
    end

    def strong(text) = "*#{escape(text)}*"

    # Slack mrkdwn reads these three characters as markup.
    def escape(text) = text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")

    def bot_mention(event)
      id = bot_user_id(event.data.to_h["integration_id"])
      id.present? ? "<@#{id}>" : "the bot"
    end

    # Slack keeps no registry of its channels here, so the row is written when a
    # channel is connected, with the name Slack gives it when the install may read it.
    def conversation_for(event, integration)
      channel = event.data.to_h["channel"].to_s
      return nil if channel.blank?

      ChatConversation.record_slack!(integration: integration, channel_id: channel, name: channel_name(integration, channel))
    end

    # Slack completes a mention from the display name only, never from the
    # username auth.test returns, so instructions name the bot by its display
    # name and fall back to the username while users:read is missing.
    def bot_name(token)
      me = Slack::Client.auth_test(token: token)
      display_name(token, me["user_id"]) || me["user"].presence
    rescue Slack::Client::Error
      nil
    end

    def person_name(integration, actor)
      display_name(integration.credentials_data["bot_token"], actor.to_h["id"])
    end

    def display_name(token, user_id)
      return nil if user_id.blank?

      profile = Slack::Client.user_info(token: token, user: user_id).dig("user", "profile").to_h
      profile["display_name"].presence || profile["real_name"].presence
    rescue Slack::Client::Error => e
      Rails.logger.info("[Chat::SlackProvider] no name for #{user_id}: #{e.message}")
      nil
    end

    def channel_name(integration, channel)
      Slack::Client.conversation_info(token: integration.credentials_data["bot_token"], channel: channel).dig("channel", "name")
    rescue Slack::Client::Error => e
      Rails.logger.info("[Chat::SlackProvider] no name for #{channel}: #{e.message}")
      nil
    end

    def install_for(event)
      data = event.data.to_h
      Slack::InstallResolver.call(company_id: event.company_id || event.project&.company_id, project_id: event.project_id,
                                  integration_id: data["integration_id"], team_id: data["team"])
    end

    # "<@UBOT> Deploy &amp; tag" → "Deploy & tag": the leading mention of the bot
    # dropped, entities decoded, whitespace trimmed. When the install can't say
    # who the bot is, any leading mention is dropped.
    def request_text(text, bot_user_id)
      return nil if text.nil?

      id = bot_user_id.present? ? Regexp.escape(bot_user_id) : "[A-Z0-9]+"
      text.sub(/\A\s*<@#{id}(?:\|[^>]*)?>/, "").gsub(/&(?:amp|lt|gt);/, ENTITIES).strip
    end

    def bot_user_id(integration_id)
      return nil if integration_id.blank?

      Integration.find_by(id: integration_id)&.credentials_data_for_display&.dig("bot_user_id")
    end

    def normalize_files(files)
      Array(files).filter_map do |f|
        next unless f.is_a?(Hash)

        f.slice("id", "name", "title", "url_private", "url_private_download", "mimetype", "filetype", "size")
      end.presence
    end
  end
end

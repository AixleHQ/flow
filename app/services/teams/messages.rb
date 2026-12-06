# frozen_string_literal: true

module Teams
  # What the chat tools do in Teams (docs/design/teams-integration.md §8.3): post,
  # edit and delete as the bot, and read a thread through Graph under the
  # resource-specific consent the app package asks for.
  module Messages
    CARD = "application/vnd.microsoft.card.adaptive"

    Posted = Struct.new(:message_id, :thread_id, keyword_init: true)
    Mention = Struct.new(:id, :name, keyword_init: true) do
      def tag = "<at>#{name}</at>"
    end

    module_function

    # A channel message without a thread starts one: Teams has no other way to
    # post at a channel's top level.
    def post(conversation, thread_id:, new_thread:, text:, card:, mentions: [])
      activity = activity(text, card, mentions)
      if conversation.channel? && (new_thread || thread_id.blank?)
        response = ConnectorClient.start_thread(conversation.teams_reference, channel_id: conversation.external_id,
                                                                              activity: activity)
        id = response["activityId"].presence || response["id"].to_s.split(";messageid=", 2).last
        return Posted.new(message_id: id, thread_id: id)
      end

      thread = thread_id if conversation.channel?
      response = ConnectorClient.send_message(conversation.teams_reference(thread_id: thread), activity)
      Posted.new(message_id: response["id"], thread_id: thread)
    end

    def update(conversation, thread_id:, message_id:, text:, card:)
      ConnectorClient.update(reference(conversation, thread_id), message_id, activity(text, card))
    end

    def delete(conversation, thread_id:, message_id:)
      ConnectorClient.delete(reference(conversation, thread_id), message_id)
    end

    # A mention notifies only with its entity, whose `text` is the <at> tag the message text carries.
    def activity(text, card, mentions = [])
      { type: "message", textFormat: "markdown", text: text.presence,
        attachments: ([ { contentType: CARD, content: card } ] if card),
        entities: mentions.map { |m| { type: "mention", text: m.tag, mentioned: { id: m.id, name: m.name } } }.presence }.compact
    end

    # The person with this Entra object id as the conversation's roster has them, or nil when
    # they are not in it. A channel's roster is its team's.
    def member(conversation, user_id)
      roster = (conversation.team_external_id.presence if conversation.channel?) || conversation.external_id
      found = ConnectorClient.member(conversation.teams_reference.merge("conversation_id" => roster), user_id)
      Mention.new(id: found["id"].presence || user_id, name: found["name"].to_s.delete("<>").strip.presence || "user")
    rescue Error => e
      raise unless [ 400, 404 ].include?(e.status.to_i)

      nil
    end

    # The Entra object id of whoever wrote a channel thread's first message; nil when an app did.
    def thread_author(conversation, thread_id:)
      GraphClient.get(conversation.tenant_id, thread_path(conversation, thread_id)).dig("from", "user", "id")
    end

    # The latest `limit` messages of a channel thread or a group chat, oldest
    # first. Personal chats have no resource-specific consent, so no reads.
    def read_thread(conversation, thread_id:, limit:)
      tenant = conversation.tenant_id
      messages = if conversation.channel?
        base = thread_path(conversation, thread_id)
        root = GraphClient.get(tenant, base)
        replies = Array(GraphClient.get(tenant, "#{base}/replies", "$top" => limit)["value"])
        [ root, *replies.sort_by { |message| message["createdDateTime"].to_s } ].last(limit)
      else
        Array(GraphClient.get(tenant, "chats/#{escape(conversation.external_id)}/messages",
                              "$top" => limit, "$orderby" => "createdDateTime desc")["value"]).reverse
      end
      messages.reject { |message| message["messageType"].to_s.start_with?("system") }.map { |message| fields(message) }
    end

    def fields(message)
      from = message["from"].to_h
      {
        id: message["id"],
        from: from.dig("user", "displayName") || from.dig("application", "displayName"),
        user_id: from.dig("user", "id"),
        bot: from["application"].present?,
        at: message["createdDateTime"],
        text: text(message.dig("body", "content"), message.dig("body", "contentType")),
        files: Array(message["attachments"]).filter_map { |attachment| attachment["name"] }.presence
      }.compact
    end

    def text(content, type)
      return content.to_s.strip unless type.to_s == "html"

      fragment = Nokogiri::HTML5.fragment(content.to_s.gsub(%r{<br\s*/?>|</p>}i, "\n"))
      fragment.css("a[href]").each do |anchor|
        href, label = link(anchor)
        anchor.content = label.blank? || label == href ? href : "#{label} (#{href})" if href
      end
      fragment.text.tr("\u00A0", " ").gsub(/[ \t]+/, " ").gsub(/ *\n */, "\n").strip
    end

    # A pasted link that Teams shows as its page's title reaches the bot as that
    # title alone: the address is only in the HTML copy of the message. Each
    # address missing from the text goes in after its title, or at the end when
    # the title is not found.
    def with_links(text, html)
      return text if html.blank?

      result = text.to_s.dup
      from = 0
      Nokogiri::HTML5.fragment(html).css("a[href]").each do |anchor|
        href, label = link(anchor)
        next if href.nil? || result.include?(href)

        at = result.index(label, from) if label.present? && label != href
        if at
          from = at + label.length
          result.insert(from, " (#{href})")
          from += href.length + 3
        else
          result << "\n#{href}"
        end
      end
      result == text.to_s ? text : result
    end

    def link(anchor)
      href = anchor["href"].to_s.strip
      [ href, anchor.text.tr("\u00A0", " ").squish ] if href.match?(%r{\Ahttps?://}i)
    end

    def thread_path(conversation, thread_id)
      "teams/#{escape(group_id(conversation))}/channels/#{escape(conversation.external_id)}/messages/#{escape(thread_id)}"
    end

    # Graph names a team by its Microsoft 365 group, which the Connector reports.
    def group_id(conversation)
      return conversation.team_aad_group_id if conversation.team_aad_group_id.present?

      group = ConnectorClient.team(conversation.teams_reference, conversation.team_external_id)["aadGroupId"]
      conversation.update!(team_aad_group_id: group)
      group
    end

    def reference(conversation, thread_id)
      conversation.teams_reference(thread_id: (thread_id if conversation.channel?))
    end

    def escape(id) = ERB::Util.url_encode(id.to_s)
  end
end

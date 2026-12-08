# frozen_string_literal: true

module Cursor
  # Cursor::SessionUsage — the usage events Cursor billed for one session.
  #
  # Every agent run Cursor bills is one event carrying the id of the chat it ran in, and
  # the chat id is the name of the chat's directory in the container
  # (`~/.cursor/chats/<workspace>/<id>/`); a subagent runs in a chat of its own. So the
  # session's events are its account's events within the session's time whose
  # `conversationId` is one of the chats its container held. When those are unknown (the
  # container was gone before cleanup could list them) the time and the account alone
  # decide, which also takes the events of the same account's sessions running alongside.
  #
  # The account is the one the token signs in as: a team seat's events are read from the
  # team, and a team owner's answer holds every member's events, so only the token's own
  # are kept.
  class SessionUsage
    PAGE_SIZE = 200
    MAX_PAGES = 20
    # An event's time is the start of its agent run, on Cursor's clock.
    CLOCK_MARGIN = 1.minute

    Result = Data.define(:events, :fetched, :matched_by, :user_id, :team_id)

    # @param conversation_ids [Array<String>] the chats the session's container held, or [] when unknown
    # @param exclude_event_ids [Enumerable<String>] events another session already holds
    def initialize(access_token:, from:, to:, conversation_ids: [], exclude_event_ids: [])
      @access_token = access_token
      @from_ms = ((from - CLOCK_MARGIN).to_f * 1000).to_i
      @to_ms = ((to + CLOCK_MARGIN).to_f * 1000).to_i
      @conversation_ids = conversation_ids.to_set
      @exclude_event_ids = exclude_event_ids.to_set
    end

    # @return [Result]
    # @raise [Cursor::Api::ApiError] when Cursor cannot be read
    def call
      me = Api.me(access_token: @access_token)
      user_id = me["userId"].presence&.to_s
      team_id = me["teamId"].presence
      fetched = fetch(team_id)
      events = fetched.select { |event| session_event?(event, user_id) }
                      .uniq { |event| event_key(event) }
                      .reject { |event| @exclude_event_ids.include?(event_key(event)) }

      Result.new(events: events, fetched: fetched.size, user_id: user_id, team_id: team_id,
                 matched_by: @conversation_ids.any? ? "conversation" : "time")
    end

    def self.event_key(event) = event["usageEventId"].presence || "#{event['timestamp']}:#{event['model']}"

    private

    def event_key(event) = self.class.event_key(event)

    def session_event?(event, user_id)
      return false unless event["timestamp"].to_i.between?(@from_ms, @to_ms)
      return false if user_id && event["owningUser"].present? && event["owningUser"].to_s != user_id

      @conversation_ids.empty? || @conversation_ids.include?(event["conversationId"])
    end

    # A seat its team does not let read the team's usage still reads its own.
    def fetch(team_id)
      pages(team_id)
    rescue Api::UnauthorizedError
      raise if team_id.nil?

      pages(nil)
    end

    def pages(team_id)
      events = []
      1.upto(MAX_PAGES) do |page|
        data = Api.usage_events(access_token: @access_token, start_ms: @from_ms, end_ms: @to_ms,
                                page: page, page_size: PAGE_SIZE, team_id: team_id)
        batch = Array(data["usageEventsDisplay"])
        events.concat(batch)
        break if batch.size < PAGE_SIZE || events.size >= data["totalUsageEventsCount"].to_i
      end
      events
    end
  end
end

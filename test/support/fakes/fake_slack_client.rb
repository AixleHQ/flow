# frozen_string_literal: true

# In-memory fake for the Slack boundary. A real object implementing
# Slack::Client's public class-method interface (exchange_code, post_message,
# update_message, delete_message, conversation_replies, upload_files,
# download_file, auth_test, conversation_info, permalink, post_ephemeral) as INSTANCE methods (R3,
# docs/testing.md §4).
# Callers stub Slack::Client onto one of these via
# SlackTestHelper#stub_slack_client!.
#
# Every method records its call so tests can assert what was sent
# (`oauth_exchanges`, `posted_messages`, `updated_messages`,
# `deleted_messages`, `replies_reads`, `uploaded_files`, `downloads`) and returns
# a realistic canned response whose SHAPE matches what
# the real Slack::Client parses out of the Slack Web API — string-keyed hashes
# for the JSON endpoints, a raw String for download_file. That shape equality is
# pinned by test/services/slack/client_contract_test.rb (R4): change a canned
# shape here and the contract test must change with it, or it fails.
class FakeSlackClient
  DEFAULT_TEAM_ID   = "T00000000"
  DEFAULT_TEAM_NAME = "Fake Workspace"
  DEFAULT_BOT_TOKEN = "xoxb-fake-0000000000-bot-token"
  DEFAULT_BOT_USER  = "U0BOTFAKE0"
  DEFAULT_BOT_ID    = "B00000000"
  DEFAULT_BOT_NAME  = "aixle-flow"
  DEFAULT_BOT_DISPLAY_NAME = "Aixle Flow"
  DEFAULT_SCOPE     = "chat:write,files:read,files:write"
  DEFAULT_FILE_BODY = "fake slack file bytes"
  WORKSPACE_HOST    = "fake-workspace.slack.com"

  # A two-message thread: a human's @mention and the bot's reply to it. Shaped
  # like conversations.replies returns them, down to `thread_ts` on both and the
  # parent's reply bookkeeping.
  DEFAULT_THREAD_PARENT = {
    "type" => "message", "user" => "U00USER000", "text" => "<@U0BOTFAKE0> ship the report",
    "ts" => "1700000000.000100", "thread_ts" => "1700000000.000100",
    "reply_count" => 1, "replies" => [ { "user" => "U0BOTFAKE0", "ts" => "1700000000.000200" } ]
  }.freeze
  DEFAULT_THREAD_REPLY = {
    "type" => "message", "subtype" => "bot_message", "text" => "On it.",
    "ts" => "1700000000.000200", "thread_ts" => "1700000000.000100", "bot_id" => DEFAULT_BOT_ID
  }.freeze

  attr_reader :oauth_exchanges, :posted_messages, :uploaded_files, :downloads,
              :updated_messages, :deleted_messages, :replies_reads, :opened_views, :openid_exchanges,
              :auth_tests, :ephemeral_messages
  # Let a test tailor the shared canned values (e.g. a specific team_id) without
  # reaching into the response builders.
  attr_accessor :team_id, :team_name, :bot_token, :bot_user_id, :bot_name, :scope, :file_body
  # conversations.info: channel id => name. A channel not listed answers
  # channel_not_found; `conversation_info_error` makes every call fail with it.
  attr_accessor :channel_names, :conversation_info_error
  # users.info: the bot answers with `bot_display_name`, anyone else in
  # `user_names` (id => display name) with theirs, the rest user_not_found;
  # `user_info_error` makes every call fail with it.
  attr_accessor :bot_display_name, :user_names, :user_info_error
  # The thread conversations.replies hands back, so a test can stage a thread
  # without knowing the wire shape. Each entry is a Slack message hash.
  attr_accessor :thread_messages
  # The claims Sign in with Slack's ID token carries (openid_token), unsigned.
  attr_accessor :openid_claims
  # An exception chat.postMessage and the file upload raise instead of answering,
  # e.g. Slack::Client::Error.new("not_in_channel") or a RateLimited.
  attr_accessor :send_error
  # An exception chat.delete raises instead of answering.
  attr_accessor :delete_error

  def initialize
    @oauth_exchanges  = []
    @posted_messages  = []
    @uploaded_files   = []
    @downloads        = []
    @updated_messages = []
    @deleted_messages = []
    @replies_reads    = []
    @opened_views     = []
    @openid_exchanges = []
    @openid_claims    = {}
    @seq              = 0

    @team_id     = DEFAULT_TEAM_ID
    @team_name   = DEFAULT_TEAM_NAME
    @bot_token   = DEFAULT_BOT_TOKEN
    @bot_user_id = DEFAULT_BOT_USER
    @bot_name    = DEFAULT_BOT_NAME
    @channel_names = {}
    @bot_display_name = DEFAULT_BOT_DISPLAY_NAME
    @user_names = {}
    @conversation_info_error = nil
    @auth_tests  = []
    @ephemeral_messages = []
    @scope       = DEFAULT_SCOPE
    @file_body   = DEFAULT_FILE_BODY

    @thread_messages = [ DEFAULT_THREAD_PARENT, DEFAULT_THREAD_REPLY ]
  end

  # --- Slack::Client public interface (JSON endpoints return string-keyed hashes) ---

  # oauth.v2.access — the full parsed body. Slack::IntegrationService reads
  # team.id / team.name, access_token, bot_user_id, scope out of it.
  def exchange_code(code:, redirect_uri:)
    @oauth_exchanges << { code: code, redirect_uri: redirect_uri }
    {
      "ok"           => true,
      "access_token" => bot_token,
      "token_type"   => "bot",
      "scope"        => scope,
      "bot_user_id"  => bot_user_id,
      "app_id"       => "A00000000",
      "team"         => { "id" => team_id, "name" => team_name },
      "enterprise"   => nil,
      "authed_user"  => { "id" => "U00USER000" }
    }
  end

  # chat.postMessage — { ok, channel, ts, message }. Slack::Notifier reads `ts`
  # out of this to address the message later and to thread file uploads under it.
  def post_message(token:, channel:, text: nil, thread_ts: nil, blocks: nil, reply_broadcast: nil, in_interaction: false)
    raise send_error if send_error

    ts = next_ts
    # `ts` is the one value here that is a RESPONSE rather than a request field;
    # recorded alongside so a test can assert what the caller did with the
    # timestamp it got back (thread a follow-up under it, report it to the agent).
    @posted_messages << {
      token: token, channel: channel, text: text, thread_ts: thread_ts, blocks: blocks,
      reply_broadcast: reply_broadcast, in_interaction: in_interaction, ts: ts
    }
    {
      "ok"      => true,
      "channel" => channel,
      "ts"      => ts,
      "message" => {
        "type"    => "message",
        "subtype" => "bot_message",
        "text"    => text.to_s,
        "ts"      => ts,
        "bot_id"  => DEFAULT_BOT_ID
      }
    }
  end

  # files.completeUploadExternal — the body the real client returns after the
  # getUploadURLExternal -> PUT bytes -> completeUploadExternal flow.
  def upload_files(token:, channel:, files:, initial_comment: nil, thread_ts: nil)
    raise send_error if send_error

    uploaded = Array(files).map do |f|
      { filename: f[:filename], title: f[:title], content: f[:content] }
    end
    @uploaded_files << {
      token: token, channel: channel, initial_comment: initial_comment,
      thread_ts: thread_ts, files: uploaded
    }
    {
      "ok"    => true,
      "files" => uploaded.each_with_index.map do |f, i|
        filename = f[:filename].presence || "file"
        id       = format("F%08dFAKE", i)
        {
          "id"        => id,
          "name"      => filename,
          "title"     => (f[:title].presence || filename),
          "mimetype"  => "text/plain",
          "size"      => f[:content].to_s.bytesize,
          "permalink" => "https://#{WORKSPACE_HOST}/files/#{id}"
        }
      end
    }
  end

  # chat.update — { ok, channel, ts, text, message }. Slack echoes back the edited
  # message, so `ts` is the one that was addressed, not a new one.
  def update_message(token:, channel:, ts:, text: nil, blocks: nil)
    @updated_messages << {
      token: token, channel: channel, ts: ts, text: text, blocks: blocks
    }
    {
      "ok"      => true,
      "channel" => channel,
      "ts"      => ts,
      "text"    => text.to_s,
      "message" => {
        "type" => "message", "subtype" => "bot_message", "text" => text.to_s,
        "ts" => ts, "bot_id" => DEFAULT_BOT_ID
      }.merge(blocks ? { "blocks" => blocks } : {})
    }
  end

  # chat.delete — { ok, channel, ts }.
  def delete_message(token:, channel:, ts:)
    raise delete_error if delete_error

    @deleted_messages << { token: token, channel: channel, ts: ts }
    { "ok" => true, "channel" => channel, "ts" => ts }
  end

  # conversations.replies — { ok, messages, has_more, response_metadata }. Returns
  # `thread_messages` (the parent plus its replies, oldest first), truncated to
  # `limit` with has_more set when there is more behind it.
  def conversation_replies(token:, channel:, ts:, limit: nil, cursor: nil)
    @replies_reads << { token: token, channel: channel, ts: ts, limit: limit, cursor: cursor }

    messages = thread_messages.map(&:dup)
    page = limit ? messages.first(limit) : messages
    has_more = page.size < messages.size
    {
      "ok"       => true,
      "messages" => page,
      "has_more" => has_more
    }.merge(has_more ? { "response_metadata" => { "next_cursor" => "fake-cursor-1" } } : {})
  end

  # File download — the raw body String (not JSON). Slack::FileIngestor writes it
  # straight into an AssetVersion.
  def download_file(url:, token:, max_bytes: nil)
    @downloads << { url: url, token: token, max_bytes: max_bytes }
    file_body.dup
  end

  # openid.connect.token — { ok, id_token } with `openid_claims` as the token's claims.
  def openid_token(code:, redirect_uri:)
    @openid_exchanges << { code: code, redirect_uri: redirect_uri }
    { "ok" => true, "id_token" => JWT.encode(openid_claims, nil, "none") }
  end

  # auth.test — { ok, url, team, user, team_id, user_id, bot_id }.
  def auth_test(token:)
    @auth_tests << { token: token }
    {
      "ok" => true, "url" => "https://#{WORKSPACE_HOST}/", "team" => team_name, "user" => bot_name,
      "team_id" => team_id, "user_id" => bot_user_id, "bot_id" => DEFAULT_BOT_ID, "is_enterprise_install" => false
    }
  end

  # users.info — { ok, user } with Slack's two names: a bot has only a real name.
  def user_info(token:, user:)
    raise Slack::Client::Error, user_info_error if user_info_error

    profile =
      if user == bot_user_id
        { "display_name" => "", "real_name" => bot_display_name }
      elsif user_names.key?(user)
        { "display_name" => user_names[user], "real_name" => "#{user_names[user]} (real)" }
      else
        raise Slack::Client::Error, "user_not_found"
      end
    { "ok" => true, "user" => { "id" => user, "name" => user.downcase, "profile" => profile } }
  end

  # chat.postEphemeral — { ok, message_ts }.
  def post_ephemeral(token:, channel:, user:, text:, thread_ts: nil)
    @ephemeral_messages << { token: token, channel: channel, user: user, text: text, thread_ts: thread_ts }
    { "ok" => true, "message_ts" => next_ts }
  end

  # chat.getPermalink — { ok, channel, permalink }.
  def permalink(token:, channel:, message_ts:)
    { "ok" => true, "channel" => channel,
      "permalink" => "https://#{WORKSPACE_HOST}/archives/#{channel}/p#{message_ts.to_s.delete('.')}" }
  end

  # conversations.info — { ok, channel } for a channel in `channel_names`.
  def conversation_info(token:, channel:)
    raise Slack::Client::Error, conversation_info_error if conversation_info_error
    raise Slack::Client::Error, "channel_not_found" unless channel_names.key?(channel)

    {
      "ok" => true,
      "channel" => {
        "id" => channel, "name" => channel_names[channel], "is_channel" => true, "is_private" => false,
        "is_archived" => false, "is_member" => true, "created" => 1_700_000_000
      }
    }
  end

  # views.open — { ok, view } echoing the view it was given.
  def open_view(token:, trigger_id:, view:)
    @opened_views << { token: token, trigger_id: trigger_id, view: view.deep_stringify_keys }
    { "ok" => true, "view" => view }
  end

  # --- Convenience readers for callers migrating in Stage B ---

  def last_opened_view
    opened_views.last&.fetch(:view)
  end

  def last_posted_message
    posted_messages.last
  end

  def last_uploaded_files
    uploaded_files.last
  end

  # The ts the last chat.postMessage handed back.
  def last_posted_message_ts
    last_posted_message&.fetch(:ts, nil)
  end

  def last_updated_message
    updated_messages.last
  end

  def last_deleted_message
    deleted_messages.last
  end

  def last_replies_read
    replies_reads.last
  end

  def last_download
    downloads.last
  end

  private

  # Slack message timestamps look like "1700000000.000123"; monotonic per fake so
  # recorded messages stay distinguishable.
  def next_ts
    @seq += 1
    "1700000000.#{format('%06d', @seq)}"
  end
end

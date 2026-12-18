# frozen_string_literal: true

module Slack
  # Thin Slack Web API client. App-level credentials come from Settings.slack.*
  # (operator-set once per deployment); per-call tokens are the workspace bot
  # tokens obtained via OAuth. Only the methods Aixle needs are implemented.
  class Client
    class Error < StandardError; end

    # Slack's answer to a call over its limit: HTTP 429 with `ratelimited` and
    # how many seconds to wait. One app's limits are shared by every company
    # that connected the workspace.
    class RateLimited < Error
      attr_reader :retry_after

      def initialize(retry_after)
        @retry_after = retry_after
        super("ratelimited")
      end
    end

    # Slack never answered: the connection failed or timed out. The call may or may
    # not have reached Slack, so a caller that retries a send can post twice.
    class Unreachable < Error
      def initialize(message = "Slack could not be reached")
        super
      end
    end

    BASE = "https://slack.com/api"

    # The read timeout is per read, not for the whole body, so a large file that keeps
    # arriving is not cut off.
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 15
    # Slack gives an interaction three seconds, for our answer and for its trigger_id alike.
    # The open timeout counts twice, for TCP and for TLS.
    INTERACTION_TIMEOUTS = { open_timeout: 0.6, timeout: 1.5 }.freeze

    class << self
      # Exchange an OAuth authorization code for a per-workspace bot token.
      # Returns the parsed response: { access_token (xoxb-), bot_user_id, scope,
      # team: { id, name }, ... }.
      def exchange_code(code:, redirect_uri:)
        post_form("oauth.v2.access", {
          client_id: Settings.slack.client_id,
          client_secret: Settings.slack.client_secret,
          code: code,
          redirect_uri: redirect_uri
        })
      end

      # Exchange a Sign in with Slack code for the person's OpenID Connect tokens.
      # Returns the parsed response, whose `id_token` names the Slack user.
      def openid_token(code:, redirect_uri:)
        post_form("openid.connect.token", {
          client_id: Settings.slack.client_id,
          client_secret: Settings.slack.client_secret,
          code: code,
          redirect_uri: redirect_uri
        })
      end

      # Open a modal for the person who just acted: `trigger_id` comes with the
      # shortcut or slash command and is valid for three seconds, once.
      def open_view(token:, trigger_id:, view:)
        post_json("views.open", token: token, payload: { trigger_id: trigger_id, view: view },
                                **INTERACTION_TIMEOUTS)
      end

      # Post a message as the bot. `blocks` (Block Kit) and `thread_ts` (reply in
      # a thread) are optional; `reply_broadcast` additionally surfaces a threaded
      # reply in the channel. Requires the chat:write scope. Returns the posted
      # message's coordinates — `ts` is what chat.update/chat.delete address later.
      # `in_interaction` is for a post made before answering Slack's own request.
      def post_message(token:, channel:, text:, thread_ts: nil, blocks: nil, reply_broadcast: nil, in_interaction: false)
        post_json("chat.postMessage", token: token, payload: {
          channel: channel, text: text, thread_ts: thread_ts, blocks: blocks,
          reply_broadcast: reply_broadcast
        }.compact, **(in_interaction ? INTERACTION_TIMEOUTS : {}))
      end

      # A message only `user` sees, in the channel (and thread) given. Requires chat:write.
      def post_ephemeral(token:, channel:, user:, text:, thread_ts: nil)
        post_json("chat.postEphemeral", token: token, payload: { channel: channel, user: user, text: text,
                                                                 thread_ts: thread_ts }.compact)
      end

      # Edit a message the bot posted, addressed by its `ts`. Slack replaces the
      # whole message: fields left nil are dropped from it, so a text-only update
      # of a Block Kit message clears its blocks. Requires the chat:write scope.
      def update_message(token:, channel:, ts:, text: nil, blocks: nil)
        post_json("chat.update", token: token, payload: {
          channel: channel, ts: ts, text: text, blocks: blocks
        }.compact)
      end

      # Delete a message the bot posted. Requires the chat:write scope.
      def delete_message(token:, channel:, ts:)
        post("chat.delete", token: token, params: { channel: channel, ts: ts })
      end

      # Read a thread: the parent message plus its replies, oldest first. `ts` is
      # the thread parent's timestamp (Slack's own argument name — not thread_ts).
      # Requires a history scope for the conversation kind (channels:history for
      # public channels, groups:history for private ones; DM threads would need
      # im:history / mpim:history, which this app does not request).
      def conversation_replies(token:, channel:, ts:, limit: nil, cursor: nil)
        post("conversations.replies", token: token, params: {
          channel: channel, ts: ts, limit: limit, cursor: cursor
        })
      end

      # Who the token is: the bot's own user id and username. Needs no scope.
      def auth_test(token:)
        post("auth.test", token: token)
      end

      # One member of the workspace, the bot included, with the names Slack
      # shows for them. Requires users:read.
      def user_info(token:, user:)
        post("users.info", token: token, params: { user: user })
      end

      # A link to one message. Needs no scope.
      def permalink(token:, channel:, message_ts:)
        post("chat.getPermalink", token: token, params: { channel: channel, message_ts: message_ts })
      end

      # One conversation's details, its name among them. Requires channels:read
      # for public channels and groups:read for private ones.
      def conversation_info(token:, channel:)
        post("conversations.info", token: token, params: { channel: channel })
      end

      # Upload one or more files and share them in a SINGLE Slack message. Each
      # file is `{ filename:, content:, title? }`; `initial_comment` becomes the
      # message text shown above the attachments. Uses Slack's external-upload flow
      # (getUploadURLExternal → POST bytes → completeUploadExternal). Requires the
      # files:write scope.
      def upload_files(token:, channel:, files:, initial_comment: nil, thread_ts: nil)
        uploaded = Array(files).map do |f|
          content  = f[:content].to_s
          filename = f[:filename].presence || "file"
          info = post("files.getUploadURLExternal", token: token,
            params: { filename: filename, length: content.bytesize })
          put_file_bytes(info["upload_url"], filename, content)
          { id: info["file_id"], title: (f[:title].presence || filename) }
        end

        post("files.completeUploadExternal", token: token, params: {
          files: uploaded.to_json,
          channel_id: channel,
          thread_ts: thread_ts,
          initial_comment: initial_comment.presence
        })
      end

      # Download a private file's bytes. `url` is an absolute Slack file URL
      # (url_private / url_private_download); requires the files:read scope. Returns
      # the raw body string (not JSON). When max_bytes is set, the body is streamed
      # and the download is aborted once it exceeds the cap (so a workspace that
      # under-reports a file's size can't OOM the worker).
      def download_file(url:, token:, max_bytes: nil)
        buffer = +"" if max_bytes
        # A retried GET starts the body over; chunks kept from the failed try would
        # be followed by the whole file again.
        discard_partial = ->(**) { buffer&.clear }
        resp = guard_transport do
          Faraday.new(request: { open_timeout: OPEN_TIMEOUT, timeout: READ_TIMEOUT }) do |f|
            f.request :retry, max: 2, interval: 0.2, retry_block: discard_partial,
                              exceptions: [ Faraday::TimeoutError, Faraday::ConnectionFailed, Faraday::SSLError ]
            # By default Net::HTTP hands over a body the connection cut short as a whole one.
            f.adapter(:net_http) { |http| http.ignore_eof = false }
          end.get(url) do |req|
            req.headers["Authorization"] = "Bearer #{token}"
            if max_bytes
              req.options.on_data = proc do |chunk, _overall|
                buffer << chunk
                raise Error, "file_exceeds_size_cap" if buffer.bytesize > max_bytes
              end
            end
          end
        end

        raise Error, "file_download_failed_#{resp.status}" unless resp.success?

        max_bytes ? buffer : resp.body
      end

      private

      # POST raw file bytes to the short-lived upload_url from getUploadURLExternal.
      # Sent as multipart/form-data (field "file"), built by hand to avoid a
      # faraday-multipart dependency.
      def put_file_bytes(upload_url, filename, content)
        boundary = "----aixle#{SecureRandom.hex(12)}"
        # Build the body in binary: file bytes may be arbitrary (png/pdf/...), and
        # appending them to a UTF-8 buffer would raise Encoding::CompatibilityError.
        body = +"".b
        body << "--#{boundary}\r\n".b
        body << %(Content-Disposition: form-data; name="file"; filename="#{filename}"\r\n).b
        body << "Content-Type: application/octet-stream\r\n\r\n".b
        body << content.to_s.b
        body << "\r\n--#{boundary}--\r\n".b

        resp = guard_transport do
          Faraday.new(request: { open_timeout: OPEN_TIMEOUT, timeout: READ_TIMEOUT }) do |f|
            f.request :retry, max: 2, interval: 0.2
            f.adapter Faraday.default_adapter
          end.post(upload_url) do |req|
            req.headers["Content-Type"] = "multipart/form-data; boundary=#{boundary}"
            req.body = body
          end
        end
        raise Error, "file_upload_failed_#{resp.status}" unless resp.success?
      end

      def post_form(path, params)
        resp = guard_transport do
          connection.post(path) do |req|
            req.headers["Content-Type"] = "application/x-www-form-urlencoded"
            req.body = URI.encode_www_form(params.compact)
          end
        end
        parse!(resp)
      end

      def post(path, token:, params: {})
        resp = guard_transport do
          connection.post(path) do |req|
            req.headers["Authorization"] = "Bearer #{token}"
            req.headers["Content-Type"] = "application/x-www-form-urlencoded"
            req.body = URI.encode_www_form(params.compact)
          end
        end
        parse!(resp)
      end

      def post_json(path, token:, payload:, open_timeout: OPEN_TIMEOUT, timeout: READ_TIMEOUT)
        resp = guard_transport do
          connection(open_timeout: open_timeout, timeout: timeout).post(path) do |req|
            req.headers["Authorization"] = "Bearer #{token}"
            req.headers["Content-Type"] = "application/json; charset=utf-8"
            req.body = payload.to_json
          end
        end
        parse!(resp)
      end

      def connection(open_timeout: OPEN_TIMEOUT, timeout: READ_TIMEOUT)
        Faraday.new(url: BASE, request: { open_timeout: open_timeout, timeout: timeout }) do |f|
          f.request :retry, max: 2, interval: 0.2
          f.adapter Faraday.default_adapter
        end
      end

      # Callers handle Slack::Client::Error; a transport failure that escaped as a
      # Faraday error went past all of them.
      def guard_transport
        yield
      rescue Faraday::Error
        raise Unreachable
      end

      # Slack always returns HTTP 200 with an { "ok": bool, "error": "..." } body.
      def parse!(resp)
        body = JSON.parse(resp.body.to_s)
        raise RateLimited, resp.headers["Retry-After"].to_i.clamp(1, 600) if body["error"] == "ratelimited"
        raise Error, (body["error"].presence || "slack_api_error") unless body["ok"]

        body
      rescue JSON::ParserError
        raise Error, "invalid_slack_response"
      end
    end
  end
end

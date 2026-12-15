# frozen_string_literal: true

# One deployment-wide Slack Events API endpoint for the multi-workspace app.
# Every connected workspace POSTs here; we verify with the app-level signing
# secret, route by `team_id` to that workspace's install (WebhookEndpoint), and
# hand off to the same normalize → publish → dispatch pipeline the generic
# gateway uses. App-uninstall / token-revocation events deactivate the install.
class Webhooks::SlackController < ActionController::API
  LIFECYCLE_EVENTS = %w[app_uninstalled tokens_revoked].freeze
  # Keep a connected channel's name current; nothing else reads these.
  RENAME_EVENTS = %w[channel_rename group_rename].freeze

  def events
    raw = request.raw_post
    payload = safe_json(raw) || {}

    # Registration handshake — echo the challenge (sent before any install exists).
    return render(plain: payload["challenge"].to_s) if payload["type"] == "url_verification"

    return head :unauthorized unless verified?(raw)

    endpoint = endpoint_for(payload["team_id"].to_s)
    return head :ok if endpoint.nil? # unknown / disconnected workspace — ack and ignore

    inner_type = payload.dig("event", "type").to_s
    if LIFECYCLE_EVENTS.include?(inner_type)
      deactivate_install(endpoint) if app_removed?(payload["event"])
      return head :ok
    end
    if RENAME_EVENTS.include?(inner_type)
      rename_channel(endpoint, payload.dig("event", "channel"))
      return head :ok
    end

    received = ReceivedWebhook.create!(
      webhook_endpoint: endpoint,
      idempotency_key: idempotency_key_for(endpoint, payload, raw),
      event_type: "slack",
      status: "received",
      raw_payload: payload
    )
    Webhooks::ProcessEventJob.perform_later(received.id)
    head :ok
  rescue ActiveRecord::RecordNotUnique
    head :ok # duplicate delivery (same event_id) — already accepted
  end

  # Interactivity: the "Run workflow" shortcut and its modal's submission
  # (docs/design/teams-integration.md §21), and clicks on the buttons agents
  # post (docs/design/chat-button-triggers.md). Slack waits three seconds, so a
  # click is only stored here; the trigger pipeline handles it after the answer.
  def interactions
    return head :unauthorized unless verified?(request.raw_post)

    payload = safe_json(params[:payload].to_s) || {}
    integration = integration_for(payload.dig("team", "id").to_s)
    return head :ok if integration.nil?

    case payload["type"]
    when "block_actions"
      accept_click(payload)
      head :ok
    when "message_action"
      Slack::RunAction.shortcut(integration, payload) if payload["callback_id"] == Slack::RunAction::CALLBACK
      head :ok
    when "view_submission"
      return head :ok unless payload.dig("view", "callback_id") == Slack::RunAction::CALLBACK

      render json: Slack::RunAction.submit(integration, payload)
    else
      head :ok
    end
  end

  # The app's slash command: `run` and `status`.
  def commands
    # Once the app is publicly distributed, Slack posts `ssl_check=1` to the command
    # URL now and then to check its certificate and asks for a 200. The request does
    # not pass the signature check; while it got a 401, Slack sent no command here.
    # https://docs.slack.dev/interactivity/implementing-slash-commands/
    return head :ok if params[:ssl_check] == "1"
    return head :unauthorized unless verified?(request.raw_post)

    integration = integration_for(params[:team_id].to_s)
    if integration.nil?
      return render(json: { response_type: "ephemeral", text: "This Slack workspace is not connected to Aixle." })
    end

    answer = Slack::RunAction.command(integration,
                                      params.permit(:command, :text, :team_id, :user_id, :channel_id, :trigger_id).to_h)
    answer ? render(json: answer) : head(:ok)
  end

  private

  # Slack delivers a click once and does not retry an answered one; the key
  # still keeps a replayed request from starting a second run. `response_url`
  # can post to the channel for half an hour, so it is not kept.
  def accept_click(payload)
    endpoint = endpoint_for(payload.dig("team", "id").to_s)
    action = Array(payload["actions"]).first.to_h
    return if endpoint.nil? || action["action_ts"].blank?

    key = [ payload.dig("container", "channel_id"), payload.dig("container", "message_ts"), action["action_id"],
            action["action_ts"], payload.dig("user", "id") ].join(":")
    received = ReceivedWebhook.create!(webhook_endpoint: endpoint, idempotency_key: "click:#{key}", event_type: "slack",
                                       status: "received", raw_payload: payload.except("token", "response_url", "trigger_id"))
    Webhooks::ProcessEventJob.perform_later(received.id)
  rescue ActiveRecord::RecordNotUnique
    nil
  end

  def integration_for(team_id)
    install = endpoint_for(team_id)&.chat_install
    install if install&.slack?
  end

  def verified?(raw)
    Webhooks::SignatureVerifier.verify(
      strategy: "slack_v0",
      secret: app_signing_secret,
      request: request,
      raw_body: raw
    ).ok?
  end

  def app_signing_secret
    Settings.slack.signing_secret
  end

  def endpoint_for(team_id)
    return nil if team_id.blank?

    WebhookEndpoint.active.find_by(slug: "slack-team-#{team_id}")
  end

  def rename_channel(endpoint, channel)
    channel = channel.is_a?(Hash) ? channel : {}
    return if channel["id"].blank? || channel["name"].blank?

    ChatConversation.in_workspace_of(endpoint.config.to_h["integration_id"]).where(provider: "slack", external_id: channel["id"])
                    .update_all(name: channel["name"], updated_at: Time.current)
  end

  # Slack also sends `tokens_revoked` when only users' tokens go (a member is
  # deactivated, a Sign in with Slack token is revoked); the bot keeps working
  # then. Only a revoked bot token means the app is gone.
  # https://docs.slack.dev/reference/events/tokens_revoked/
  def app_removed?(event)
    return true if event["type"] == "app_uninstalled"

    tokens = event["tokens"]
    tokens.is_a?(Hash) && Array(tokens["bot"]).any?
  end

  # The app left the workspace, so it left it for every company that connected it.
  def deactivate_install(endpoint)
    endpoint.update(enabled: false)
    installs = Integration.where(id: endpoint.config.to_h["integration_id"])
    workspace_id = installs.pick(:chat_workspace_id)
    installs = installs.or(Integration.where(chat_workspace_id: workspace_id, provider: :slack)) if workspace_id
    installs.update_all(status: "inactive", updated_at: Time.current)
    ChatWorkspace.where(id: workspace_id).update_all(status: "inactive", updated_at: Time.current) if workspace_id
  end

  def idempotency_key_for(endpoint, payload, raw)
    payload["event_id"].presence || Digest::SHA256.hexdigest("#{endpoint.id}:#{raw}")
  end

  def safe_json(raw)
    JSON.parse(raw)
  rescue JSON::ParserError, TypeError
    nil
  end
end

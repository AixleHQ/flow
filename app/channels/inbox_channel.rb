# frozen_string_literal: true

# Tells an app that the person's Inbox changed, so it reloads
# GET /api/client/v1/notifications (docs/design/client-api.md). It carries the
# signal the web Inbox page gets (`{type: "refresh"}`), never the items.
class InboxChannel < ApplicationCable::Channel
  GRANT_CHECK_INTERVAL = 1.minute

  periodically :end_when_signed_out, every: GRANT_CHECK_INTERVAL

  def subscribed
    return reject unless signed_in?

    stream_from InertiaCable::Streams::StreamName.stream_name_from(Notifications.stream_for(current_user))
  end

  private

  def end_when_signed_out
    return if @signed_out || signed_in?

    @signed_out = true
    stop_all_streams
    transmit({ type: "signed_out" })
  end

  # A browser's socket closes with its session (UserSession.revoke_all_for!). An
  # app's token is read once, when its socket opens, so its grant is read again
  # here: signed out on Profile → Security, at the revocation endpoint, or by
  # an account that can no longer sign in.
  def signed_in?
    grant = connection.client_grant
    return true if grant.nil?

    MCPAuthGrant.active.signing_in_apps.exists?(id: grant.id) && User.authenticatable.exists?(id: grant.user_id)
  end
end

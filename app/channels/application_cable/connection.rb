# frozen_string_literal: true

module ApplicationCable
  class Connection < ActionCable::Connection::Base
    # The user alone: signing out, suspending and revoking a membership drop a user's
    # connections with `remote_connections.where(current_user:)`, and ActionCable
    # refuses a lookup that leaves out any identifier.
    identified_by :current_user

    # Set when one of Aixle's own apps connected with its access token rather than
    # a browser cookie (docs/design/client-api.md); InboxChannel checks it stays live.
    attr_reader :client_grant

    def connect
      self.current_user = find_verified_user || reject_unauthorized_connection
      logger.info "[ActionCable] Connected: user=#{current_user&.id}"
    end

    private

    def find_verified_user
      token = bearer_token
      return client_user(token) if token

      cookie_user
    end

    # A token that is not a live `cli` grant is refused outright, never retried
    # as a cookie: the app sent it to be signed in by it.
    def client_user(token)
      grant = MCPAuthToken.authenticate(token)
      return nil unless grant&.cli?

      @client_grant = grant
      grant.user
    end

    def bearer_token
      header = request.headers["Authorization"].to_s
      header.delete_prefix("Bearer ").presence if header.start_with?("Bearer ")
    end

    # The same rule as AuthConcern#current_user: a live UserSession of an
    # authenticatable user. A cookie from before database sessions carries only the
    # user id, and the next page load turns it into a session row.
    def cookie_user
      user_session_id = request.session[:user_session_id]
      return sessionless_cookie_user if user_session_id.blank?

      user_session = UserSession.find_by(id: user_session_id)
      user_session&.live? ? User.authenticatable.find_by(id: user_session.user_id) : nil
    end

    def sessionless_cookie_user
      user = User.authenticatable.find_by(id: request.session[:user_id])
      user if user&.accepts_sessionless_cookie?
    end
  end
end

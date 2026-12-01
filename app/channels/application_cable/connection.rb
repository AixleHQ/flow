# frozen_string_literal: true

module ApplicationCable
  class Connection < ActionCable::Connection::Base
    # The user alone: signing out, suspending and revoking a membership drop a user's
    # connections with `remote_connections.where(current_user:)`, and ActionCable
    # refuses a lookup that leaves out any identifier.
    identified_by :current_user

    def connect
      self.current_user = find_verified_user || reject_unauthorized_connection
      logger.info "[ActionCable] Connected: user=#{current_user&.id}"
    end

    private

    # The same rule as AuthConcern#current_user: a live UserSession of an
    # authenticatable user. A cookie from before database sessions carries only the
    # user id, and the next page load turns it into a session row.
    def find_verified_user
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

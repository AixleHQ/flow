# frozen_string_literal: true

module Web
  module Company
    # Settings → Google Workspace (docs/design/google-personal-connections.md decision 3): the
    # company's own Google client opens the mailboxes of everyone who connects through it,
    # so only the client's own admins see and change it, never an agency's.
    class GoogleWorkspacesPolicy < ApplicationPolicy
      def show? = client_admin?
      def update? = client_admin?
      def destroy? = client_admin?
      def remove_connection? = client_admin?
    end
  end
end

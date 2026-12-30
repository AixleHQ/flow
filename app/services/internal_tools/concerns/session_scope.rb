# frozen_string_literal: true

module InternalTools
  module Concerns
    # SessionScope — which OTHER sessions the current session may look at.
    #
    # A session is not a person, so it cannot have its own access level. It
    # borrows its owner's: the same `readable_by` + `visible_to` pair the web
    # UI and the personal MCP server apply, asked on behalf of the user the
    # session runs as. On top of that, the listing is pinned to the session's
    # own project — a supervising agent watches its neighbours, never the whole
    # company.
    #
    # `supervision_scope` is the reachability half alone: session_list reports a
    # session its owner keeps private the way the Sessions & Runs list does, with
    # its content left out. Reading one goes through `find_supervised_session`,
    # which answers not-found for it, matching PersonalTools::Base.
    module SessionScope
      private

      def supervision_owner
        session&.user
      end

      def supervision_scope
        return TerminalSession.none if supervision_owner.nil? || session.project_id.blank?

        TerminalSession.readable_by(supervision_owner).where(project_id: session.project_id)
      end

      def find_supervised_session(id)
        supervision_scope.visible_to(supervision_owner).find_by(id: id) if supervision_owner
      end
    end
  end
end

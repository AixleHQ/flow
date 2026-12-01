# frozen_string_literal: true

module InternalTools
  module Concerns
    # The email thread a run was started from (shared_context["email"]), for the email_* tools.
    module EmailContext
      private

      def email_origin
        workflow_run&.shared_context.to_h["email"].to_h
      end

      # → [inbox, thread_key, error]
      def email_thread
        origin = email_origin
        return [ nil, nil, error("This run was not started by an email, so there is no thread to use.") ] if origin.blank?

        inbox = EmailInbox.find_by(id: origin["inbox_id"], project_id: project&.id)
        return [ nil, nil, error("The address this run's email came to no longer exists.") ] if inbox.nil?

        [ inbox, origin["thread_key"], nil ]
      end
    end
  end
end

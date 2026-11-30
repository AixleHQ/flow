# frozen_string_literal: true

module EmailTriggers
  # What a run started by an email finds in /workspace/assets/email.json: the
  # event's data plus the text, read from the journal at the moment the step
  # starts, so the text is kept only as long as the journal keeps it.
  module Payload
    PATH = "#{Asset::CONTAINER_DIR}/email.json".freeze

    module_function

    def for_run(workflow_run)
      origin = workflow_run&.shared_context.to_h["email"].to_h
      return nil if origin.blank?

      message = EmailMessage.find_by(id: origin["email_message_id"], email_inbox_id: origin["inbox_id"])
      origin.merge(
        "text" => message&.text.to_s,
        "inline_parts" => Array(message&.attachments).select { |file| file["inline"] }.map { |file| file["filename"] }
      )
    end
  end
end

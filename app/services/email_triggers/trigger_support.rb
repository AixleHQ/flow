# frozen_string_literal: true

module EmailTriggers
  # What TriggerEngine does differently for an `email.received` event the
  # receiver published: the run's email context, the board task a thread is
  # about, and one run per thread at a time (docs/design/email-triggers.md §6–§7).
  #
  # Only events the receiver published qualify: a generic webhook chooses its
  # own event type and data, and must not reach any of this.
  module TriggerSupport
    SOURCE = "email"
    DEFAULT_TITLE = "{{email.subject}}"
    NO_SUBJECT = "(no subject)"
    SKIP_IN_PROGRESS = "email_thread_run_in_progress"
    COALESCED = "email_followed_up"
    BODY_PREVIEW = 4_000

    module_function

    def subject(inbox_id, thread_key)
      "email:#{inbox_id}:#{thread_key}"
    end

    def event?(event)
      event&.source == SOURCE && event.data.to_h["email"].is_a?(Hash)
    end

    def email_data(event)
      event.data.to_h["email"].to_h
    end

    def message_for(event)
      EmailMessage.find_by(id: email_data(event)["email_message_id"], email_inbox_id: email_data(event)["inbox_id"])
    end

    def run_context(event)
      return {} unless event?(event)

      { "email" => email_data(event).slice("inbox_id", "inbox", "tag", "email_message_id", "message_id", "thread_key",
                                           "is_reply", "from", "to", "cc", "subject", "received_at", "authenticated",
                                           "has_attachments", "attachment_names") }
    end

    def run_in_progress?(binding, event)
      return false unless binding&.email? && event?(event)

      Triggers::SubjectRuns.in_progress?(workflow_id: binding.workflow_id, source: SOURCE, subject: event.subject)
    end

    def follow_up_dispatch(run, subject)
      Triggers::SubjectRuns.follow_up_dispatch(run, source: SOURCE, subject: subject,
                                                    skip_reason: SKIP_IN_PROGRESS, coalesced: COALESCED)
    end

    # The active task in the binding's project linked to this thread. Several is
    # ambiguous, and no task is better than the wrong one.
    def linked_task(binding, event)
      links = links_for(binding, event).to_a
      return links.first.board_task if links.one?

      Rails.logger.info("[EmailTriggers::TriggerSupport] ambiguous thread for binding #{binding.id}") if links.many?
      nil
    end

    def find_or_create_task(binding, event)
      lock!(binding, event)
      linked_task(binding, event) || yield
    end

    def link!(task, binding, event)
      data = email_data(event)
      return if task.nil? || data["thread_key"].blank?

      ExternalResource.find_or_create_by!(
        board_task: task, kind: ExternalResource::EMAIL_THREAD, provider: SOURCE,
        instance: data["inbox_id"].to_s, external_id: data["thread_key"]
      ) do |link|
        link.data = { "workflow_id" => binding.workflow_id, "binding_id" => binding.id, "subject" => data["subject"] }.compact
      end
    end

    def task_body(event)
      data = email_data(event)
      from = data.dig("from", "name").present? ? "#{data.dig('from', 'name')} <#{data.dig('from', 'address')}>" : data.dig("from", "address")
      text = message_for(event)&.text.to_s
      text = "#{text[0, BODY_PREVIEW]}…" if text.length > BODY_PREVIEW
      [ "Email from #{from}", text.presence ].compact.join("\n\n")
    end

    def title(binding, event)
      template = binding.subject_title_template.presence || DEFAULT_TITLE
      rendered = template.gsub(/\{\{\s*([\w.]+)\s*\}\}/) do
        key = Regexp.last_match(1)
        next (event.occurred_at || Time.current).to_date.to_s if key == "date"

        key.split(".").reduce(event.data.to_h) { |value, part| value.is_a?(Hash) ? value[part] : nil }.to_s
      end
      rendered.strip.presence || NO_SUBJECT
    end

    def links_for(binding, event)
      data = email_data(event)
      ExternalResource.identifying(provider: SOURCE, instance: data["inbox_id"], external_id: data["thread_key"],
                                   kind: ExternalResource::EMAIL_THREAD)
                      .joins(board_task: :board).where(boards: { project_id: binding.project_id })
                      .merge(BoardTask.active).includes(:board_task).order(:created_at, :id)
    end

    def lock!(binding, event)
      data = email_data(event)
      ActiveRecord::Base.connection.execute(
        ActiveRecord::Base.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))",
                                                [ binding.project_id, ExternalResource::EMAIL_THREAD, data["inbox_id"],
                                                  data["thread_key"] ].join(":") ])
      )
    end
  end
end

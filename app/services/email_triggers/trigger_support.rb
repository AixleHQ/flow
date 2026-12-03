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
    REPLY_PREFIX = /\A(?:\s*(?:re|fwd?|aw|wg|sv|vs|antw|tr|rif|res|enc|odp|回复|回覆|答复|转发|轉寄)\s*(?:\[\d+\]|\(\d+\))?\s*[:：])+\s*/i

    module_function

    def subject(inbox_id, thread_key)
      "email:#{inbox_id}:#{thread_key}"
    end

    # A filter reads the subject without the Re: and Fwd: that mail clients put
    # before it, so a thread's replies match what its first email matched.
    def filter_data(data)
      email = data.to_h["email"]
      return data unless email.is_a?(Hash) && email["subject"].is_a?(String)

      data.merge("email" => email.merge("subject" => email["subject"].sub(REPLY_PREFIX, "")))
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
                                           "has_attachments", "attachment_names", "attachments") }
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
      email_body(data.dig("from", "name"), data.dig("from", "address"), message_for(event)&.text)
    end

    # The thread's card holds its first email as the description; a later email
    # in the thread lands on it as a comment, since Flow is the thread's only home.
    def comment_on_cards(message)
      tasks = thread_links(message.email_inbox.project_id, message.email_inbox_id, message.thread_key).map(&:board_task)
      tasks.each do |task|
        task.task_comments.create!(author_type: :system, body: email_body(message.from_name, message.from_address, message.text))
      end
      tasks
    end

    def email_body(name, address, text)
      from = name.present? ? "#{name} <#{address}>" : address
      text = text.to_s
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
      thread_links(binding.project_id, data["inbox_id"], data["thread_key"])
    end

    def thread_links(project_id, inbox_id, thread_key)
      ExternalResource.identifying(provider: SOURCE, instance: inbox_id, external_id: thread_key,
                                   kind: ExternalResource::EMAIL_THREAD)
                      .joins(board_task: :board).where(boards: { project_id: project_id })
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

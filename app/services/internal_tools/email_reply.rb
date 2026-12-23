# frozen_string_literal: true

module InternalTools
  # Platform tool: answer, in the same email thread, the email that started the
  # run (docs/design/email-triggers.md §8.1). There is no address argument: it
  # writes only to the thread's people.
  class EmailReply < Base
    include Concerns::EmailContext
    include Concerns::ToolFiles

    tool do
      display_name "Email Reply"
      description "Reply in the email thread this run was started from, from the trigger's address. `text` is the message in Markdown, sent formatted: headings, lists, tables, bold and links. Write a long URL as `[title](url)`. HTML tags are shown as typed, and an image becomes a link to it. `files` attach files, each entry setting EXACTLY ONE source: `content` (inline text, needs `filename`), `file_path` (a path in the running container) or `asset_id` (a project asset). The reply goes to the sender of the latest email in the thread; `reply_all: true` copies the other people that email was addressed to. It is refused when that sender is not authenticated (the address may be forged), when the run has sent 5 emails, or when the address's replies are paused. Returns JSON {message_id, to, cc}."
      tags :messaging, :email
      input_schema({
        type: "object",
        required: [ "text" ],
        properties: {
          text: { type: "string", description: "The reply, in Markdown." },
          reply_all: { type: "boolean", description: "Also copy the other people the email was addressed to. Default false." },
          files: {
            type: "array",
            items: {
              type: "object",
              properties: {
                content: { type: "string", description: "Inline text content (requires filename)." },
                file_path: { type: "string", description: "A path inside the running container." },
                asset_id: { type: "integer", description: "A project asset id." },
                filename: { type: "string", description: "The file's name in the email." }
              }
            }
          }
        }
      })
    end

    def execute
      return error("`text` is required") if params[:text].blank?

      inbox, thread_key, thread_error = email_thread
      return thread_error if thread_error

      replying_to = inbox.email_messages.inbound.accepted.where(thread_key: thread_key).order(:created_at, :id).last
      return error("There is no email in this thread to answer.") if replying_to.nil?

      files, files_error = build_files
      return files_error if files_error

      redactor = Sessions::SecretRedactor.for_session(session)
      message = EmailTriggers::ReplySender.call(
        replying_to: replying_to, text: redactor.call(params[:text].to_s), workflow_run: workflow_run,
        reply_all: ActiveModel::Type::Boolean.new.cast(params[:reply_all]) || false,
        files: files.map { |file| { filename: redactor.call(file[:filename].to_s), content: file[:content] } }
      )
      success({ message_id: message.message_id, to: message.to_addresses, cc: message.cc_addresses }.to_json)
    rescue EmailTriggers::ReplySender::Refused => e
      error(e.message)
    rescue Net::SMTPError, IOError, SystemCallError, Timeout::Error => e
      error("The email could not be sent: #{e.class.name.demodulize}")
    end
  end
end

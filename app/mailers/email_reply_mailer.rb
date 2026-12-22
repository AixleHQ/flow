# frozen_string_literal: true

# An agent's answer in an email thread, sent from the trigger's own address
# (docs/design/email-triggers.md §8). Not an ApplicationMailer: no layout and no
# logo, the agent's Markdown as text and as HTML, and its own SMTP endpoint —
# replies leave from a separate SES region so their reputation cannot touch
# sign-in mail.
class EmailReplyMailer < ActionMailer::Base
  def reply(from:, to:, cc:, subject:, text:, message_id:, in_reply_to:, references:, tag:, files: [])
    files.each { |file| attachments[file[:filename]] = file[:content] }
    headers["Message-ID"] = "<#{message_id}>"
    headers["In-Reply-To"] = "<#{in_reply_to}>" if in_reply_to.present?
    headers["References"] = references.map { |id| "<#{id}>" }.join(" ") if references.present?
    headers["Auto-Submitted"] = "auto-replied"
    configuration_set = EmailTriggers::Config.reply_configuration_set
    if configuration_set
      headers["X-SES-CONFIGURATION-SET"] = configuration_set
      headers["X-SES-MESSAGE-TAGS"] = "#{EmailTriggers::DeliveryEvents::TAG}=#{tag}"
    end

    mail(from: from, to: to, cc: cc.presence, subject: subject,
         delivery_method_options: EmailTriggers::Config.reply_smtp_settings) do |format|
      format.text { render plain: text }
      format.html { render html: EmailTriggers::ReplyHtml.render(text).html_safe }
    end
  end
end

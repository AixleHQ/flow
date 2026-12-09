# frozen_string_literal: true

# The daily Inbox digest (Notifications::Digest).
class NotificationDigestMailer < ApplicationMailer
  def daily(user, lines)
    @lines_by_company = lines.group_by { |line| line[:company] }
    @count = lines.size
    @url = notifications_url
    mail(to: user.email, subject: "#{@count} unread in your Aixle Flow Inbox")
  end
end

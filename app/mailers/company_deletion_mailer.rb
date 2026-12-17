# frozen_string_literal: true

class CompanyDeletionMailer < ApplicationMailer
  # To every owner, once, when the company is marked for deletion: nobody can
  # sign in to it any more, so this is the only place they hear of it.
  def scheduled(company, recipient)
    @company = company
    @recipient = recipient
    @deleted_on = company.deletion_due_at.strftime("%B %-d, %Y")
    @support_email = Settings.support_email

    mail(
      to: recipient.email,
      subject: "#{@company.branded_name} will be deleted on #{@deleted_on}"
    )
  end
end

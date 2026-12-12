# frozen_string_literal: true

module Feedback
  # Tells the feedback channel a paying company changed how many workers it
  # pays for, and what all paying companies run between them now. A company on
  # a trial or one we carry pays for none, so its changes are not posted.
  class WorkersChangeAnnouncement
    # `by` is who changed it; `as` the member they were impersonating, if any.
    def self.later(company, from:, to:, by:, as: nil)
      return if from == to

      Announcement.later(company_id: company&.id) do
        new(company, from: from, to: to, by: by, as: as).text if PayingCompanyAnnouncement.paying?(company)
      end
    end

    def initialize(company, from:, to:, by:, as: nil)
      @company = company
      @from = from
      @to = to
      @by = by
      @as = as
    end

    def text
      Announcement.text("👷 Workers changed: #{@company.name}",
                        "Workers" => "#{@from || 'no limit'} → #{@to || 'no limit'}",
                        "Changed by" => changed_by,
                        "Payer" => PayingCompanyAnnouncement::PAYERS[@company.billing_provider],
                        "Tenant ID" => @company.id,
                        "All paying workers" => all_paying_workers)
    end

    private

    def changed_by
      by = Announcement.person(@by)
      @as && @as != @by ? "#{by}, as #{Announcement.person(@as)}" : by
    end

    def all_paying_workers
      limits = SessionConcurrencyLimit.for_companies.where(scope_id: PayingCompanyAnnouncement.paying.select(:id))
      companies = limits.count
      "#{limits.sum(:max_sessions)} across #{companies} #{'company'.pluralize(companies)}"
    end
  end
end

# frozen_string_literal: true

module Feedback
  # Tells the feedback channel a company was created, and by which path.
  class NewCompanyAnnouncement
    SOURCES = {
      "signup" => "Self-serve signup (/workspace/new)",
      "marketplace" => "AWS Marketplace signup",
      "admin" => "Admin"
    }.freeze

    # `by` is whoever created it: the person signing up, or the operator in the
    # admin. `invited` is the owner that operator invited, if any.
    def self.later(company, source:, by:, invited: nil)
      Announcement.later(company_id: company&.id, source: source) do
        new(company, source: source, by: by, invited: invited).text
      end
    end

    def initialize(company, source:, by:, invited: nil)
      @company = company
      @source = SOURCES.fetch(source)
      @by = by
      @invited = invited
    end

    def text
      Announcement.text("🆕 New tenant: #{@company.name}",
                        "Source" => @source,
                        "Tenant ID" => @company.id,
                        "Domain" => @company.email_domain,
                        "Created by" => Announcement.person(@by),
                        "Owner invited" => @invited,
                        "Created" => @company.created_at.utc.strftime("%Y-%m-%d %H:%M UTC"))
    end
  end
end

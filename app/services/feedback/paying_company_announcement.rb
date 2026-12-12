# frozen_string_literal: true

module Feedback
  # Tells the feedback channel a company started paying: a card through Stripe
  # Checkout, or a subscription AWS Marketplace confirmed.
  class PayingCompanyAnnouncement
    PAYERS = {
      Company::BILLING_PROVIDER_STRIPE => "Card (Stripe)",
      Company::BILLING_PROVIDER_AWS_MARKETPLACE => "AWS Marketplace"
    }.freeze

    # `by` is the person who paid: who opened Checkout, or who accepted or
    # registered the Marketplace subscription. `billing_email` is the address
    # typed on Stripe's page, which need not be theirs.
    def self.later(company, by:, billing_email: nil)
      Announcement.later(company_id: company&.id) { new(company, by: by, billing_email: billing_email).text }
    end

    # Active with someone sending it an invoice. `billing_billable` alone also
    # counts an active company nobody has ever charged.
    def self.paying
      return Company.none unless Deployment.saas?

      Company.billing_billable.where(billing_provider: PAYERS.keys)
    end

    def self.paying?(company) = paying.exists?(id: company.id)

    def initialize(company, by:, billing_email: nil)
      @company = company
      @by = by
      @billing_email = billing_email
    end

    def text
      Announcement.text("💳 New paying customer: #{@company.name}",
                        "Payer" => PAYERS.fetch(@company.billing_provider, @company.billing_provider),
                        "Tenant ID" => @company.id,
                        "Domain" => @company.email_domain,
                        "Paid by" => Announcement.person(@by),
                        "Billing email" => (@billing_email unless @billing_email == @by&.email),
                        "Workers" => SessionConcurrencyLimit.for_company(@company.id),
                        "Tenant since" => Announcement.tenant_since(@company))
    end
  end
end

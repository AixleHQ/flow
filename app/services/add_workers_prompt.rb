# frozen_string_literal: true

# Whether to suggest adding workers to a company, and how
# (docs/design/worker-priorities.md §8). Only where we host, never for a company
# we carry, and only once sessions have waited a while because every worker the
# company has is busy. A project at its maximum, or workers guaranteed to other
# projects, cost nothing to fix, and a worker bought for them would not help.
class AddWorkersPrompt
  KINDS = %w[card trial aws_marketplace ask_admin].freeze

  def initialize(company:, membership:, now: Time.current)
    @company = company
    @membership = membership
    @now = now
  end

  # For a screen about the whole company's queue. { kind:, listing_url: } or nil.
  def for_company(forecast) = prompt(full(forecast))

  # For one queued session's screen: only when that session itself waits for
  # the company's workers.
  def for_session(forecast, session)
    waits = full(forecast)
    return nil unless waits.any? { |entry| entry.admission.terminal_session_id == session.id }

    prompt(waits)
  end

  private

  attr_reader :company, :membership

  def full(forecast) = forecast.waiting.select { |entry| entry.cause == "company_full" }

  def prompt(waits)
    return nil unless Deployment.saas? && company && !company.managed_by_aixle?

    longest = waits.map { |entry| entry.admission.created_at }.min
    return nil if longest.nil? || @now - longest < SessionAdmissionPolicy.add_workers_after

    { kind: kind, listing_url: (Billing::MarketplaceListing.listing_url if kind == "aws_marketplace") }
  end

  def kind
    @kind ||= if !membership&.admin? then "ask_admin"
    elsif Billing::Trial.workers_fixed?(company) then "trial"
    elsif company.billing_payer.aws_marketplace? then "aws_marketplace"
    else "card"
    end
  end
end

# frozen_string_literal: true

module Companies
  # Hosted deployments only: the customers that stopped at the end of their trial,
  # or never got their AWS Marketplace subscription confirmed, and have stayed so
  # for AFTER without ever paying. Marked for deletion while
  # Settings.abandoned_trials.mark is on; otherwise only named in the log, so an
  # operator can read who would go before anyone does.
  class AbandonedTrials
    AFTER = 90.days

    # Company#billing_status `allowance` (a block without a reason reads the same)
    # and `awaiting_subscription`.
    STOPPED_REASONS = [ nil, "allowance", "awaiting_subscription" ].freeze

    Result = Data.define(:marked, :would_mark)

    def self.call(now: Time.current, mark: Settings.abandoned_trials.mark) = new(now:, mark:).call

    def initialize(now: Time.current, mark: false)
      @cutoff = now - AFTER
      @mark = mark
    end

    def call
      found = candidates
      return Result.new(marked: [], would_mark: found.map(&:id)) unless @mark

      marked = found.select { |company| schedule(company) }
      Result.new(marked: marked.map(&:id), would_mark: [])
    end

    def candidates
      return [] unless Deployment.saas?

      companies = Company.active
                         .where(account_segment: "customer", first_paid_at: nil, billing_state: "blocked",
                                billing_block_reason: STOPPED_REASONS)
                         .where("deletion_restored_at IS NULL OR deletion_restored_at <= ?", @cutoff)
                         .to_a
      stopped = CompanyBillingStateChange.where(company_id: companies.map(&:id)).group(:company_id).maximum(:occurred_at)
      companies.select { |company| (stopped[company.id] || stopped_before_the_log(company)) <= @cutoff }
    end

    private

    # The billing log is younger than the oldest companies: one that has not
    # changed its billing state since stopped no later than the end of its trial.
    def stopped_before_the_log(company)
      return company.created_at unless company.trial_started_at

      company.trial_started_at + Billing::Trial.allowance_seconds(company)
    end

    def schedule(company)
      company.schedule_deletion
      return true if company.save

      Rails.logger.warn("[Companies::AbandonedTrials] company #{company.id} not marked: " \
                        "#{company.errors.full_messages.to_sentence}")
      false
    end
  end
end

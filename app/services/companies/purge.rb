# frozen_string_literal: true

module Companies
  # Destroys the companies whose time pending deletion is up, the way the admin's
  # Destroy does. One that cannot go today — a session's runtime still being
  # torn down, a subscription that started billing it after all — stays pending
  # and is tried again on the next run.
  class Purge
    Result = Data.define(:purged, :held)

    def self.call(now: Time.current) = new(now:).call

    def initialize(now:)
      @now = now
    end

    def call
      purged = []
      held = []
      Company.pending_deletion.where(deletion_due_at: ..@now).find_each do |company|
        purge(company) ? purged << company.id : held << company.id
      end
      Result.new(purged:, held:)
    end

    private

    def purge(company)
      refusal = company.deletion_refusal
      return hold(company, refusal) if refusal
      return true if company.destroy

      hold(company, company.errors.full_messages.to_sentence)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.error.report(e, handled: true, context: { company_id: company.id })
      hold(company, e.message)
    end

    def hold(company, reason)
      Rails.logger.warn("[Companies::Purge] company #{company.id} kept: #{reason}")
      false
    end
  end
end

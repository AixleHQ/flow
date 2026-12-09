# frozen_string_literal: true

module Agencies
  # Whether attaching a workspace to an agency waits for an operator
  # (docs/design/agency-partners.md §5.3): one already paying us, or one we
  # carry, is revenue we have without the agency. A workspace on its trial is not.
  module Approval
    TRIAL_STATUSES = %w[trial_active trial_expired].freeze

    module_function

    def needed?(company)
      return true if company.managed_by_aixle?

      !Billing::AccountClassification.new(company).account_status.in?(TRIAL_STATUSES)
    end
  end
end

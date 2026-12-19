# frozen_string_literal: true

# Which product this installation is, which decides two things: who owns the
# capacity number, and who is billed for it.
#
#   self_hosted      the customer runs it and pays nobody for it. Their admin
#                    sets the capacity, and nothing is metered.
#   saas             we host it and invoice per organisation through Stripe.
#                    Only a platform administrator moves the number.
#   aws_marketplace  the customer runs it in their own AWS account and AWS
#                    invoices them. Their admin sets the capacity, and the
#                    installation meters the whole of it to AWS.
#
# UNSET READS AS SELF_HOSTED, so an installation someone runs for themselves
# needs no setting. The dangerous direction is a hosted installation whose
# variable went missing: every company unbounded, nobody invoiced. A hosted
# installation configures Stripe and self-hosted ones do not, so the boot refuses
# the two together (#stripe_without_saas?, config/initializers/required_env.rb).
# A value that is set but not recognised still reads as saas: whoever set it
# meant something other than the default.
module Deployment
  SELF_HOSTED = "self_hosted"
  SAAS = "saas"
  AWS_MARKETPLACE = "aws_marketplace"

  MODES = [ SELF_HOSTED, SAAS, AWS_MARKETPLACE ].freeze

  # The Marketplace deployment tier starts at three workers per company (board #191).
  MARKETPLACE_MINIMUM_WORKERS = 3

  class << self
    def mode
      raw = Settings.deployment&.mode.to_s.strip.downcase
      return raw if MODES.include?(raw)

      return SELF_HOSTED if raw.empty?

      Rails.logger.error(
        "[Deployment] DEPLOYMENT_MODE=#{raw.inspect} is not one of #{MODES.join(', ')}; reading as #{SAAS}"
      )
      SAAS
    end

    # Whether a stranger may sign a company up here, which also decides whether
    # the page that sells it exists. Hosted only — elsewhere a workspace is made
    # by the operator or bought through AWS — and off until an operator says
    # otherwise, because the screens ship before the product is ready to take
    # strangers and a half-open door is worse than a closed one.
    def self_serve_signup? = saas? && Settings.registration&.enabled == true

    def self_hosted? = mode == SELF_HOSTED
    def saas? = mode == SAAS
    def aws_marketplace? = mode == AWS_MARKETPLACE

    # A company with no limit is unbounded, and "unlimited" has no encoding in a
    # metering record — AWS Marketplace takes a quantity or nothing. So where the
    # installation meters itself to AWS, every company must carry a number.
    def requires_bounded_companies? = aws_marketplace?

    def minimum_workers = aws_marketplace? ? MARKETPLACE_MINIMUM_WORKERS : 1

    # Whether capacity is charged for at all. A company admin may raise their own
    # limit wherever it is, because raising it raises what they pay; they may
    # never clear it, because an unbounded company is one nobody is invoiced for.
    # Only a platform administrator may leave a company without a number, and
    # only where AWS is not the one counting.
    def bills_capacity? = !self_hosted?

    def stripe_without_saas? = self_hosted? && Settings.stripe&.secret_key.present?

    def misconfigured?
      raw = Settings.deployment&.mode.to_s.strip
      raw.present? && !MODES.include?(raw.downcase)
    end
  end
end

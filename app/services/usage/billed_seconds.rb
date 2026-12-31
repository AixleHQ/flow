# frozen_string_literal: true

module Usage
  # The worker-seconds each provider took, per company and UTC day: the meter's
  # ledger (CapacityMeter#claim), and the last usage of a subscription that
  # ended, which is sent outside it. Not offered seconds: the part of an hour
  # before a company started paying is offered and never billed.
  class BilledSeconds
    COLUMNS = %i[billed_stripe_seconds billed_aws_seconds].freeze

    LEDGER_ENTRY = "CROSS JOIN LATERAL jsonb_each_text(capacity_meter_reports.breakdown) AS entry(company_id, seconds)"
    COMPANY = Arel.sql("entry.company_id::bigint")
    DAY = Arel.sql("(date_trunc('day', capacity_meter_reports.period_start))::date")

    # The event Stripe took for the company (Meter::Stripe#deliver), in any state
    # of the row. Never whether the company has a customer now: an hour sent
    # before it had one was billed to nobody. A row from before receipts were
    # kept counts where it says it left no company unbilled.
    STRIPE_RECEIPTED = "(capacity_meter_reports.receipts ->> entry.company_id IS NOT NULL " \
                       "OR (capacity_meter_reports.receipts = '{}' AND capacity_meter_reports.state = 'reported' " \
                       "AND capacity_meter_reports.external_id LIKE '%:unbilled=0'))"

    # AWS's own receipt for the company's licence (Meter::AwsMarketplaceSaas#receipts),
    # in any state of the row: receipts are written before a refusal of another
    # licence fails it.
    AWS_RECEIPTED = "EXISTS (SELECT 1 FROM marketplace_licenses " \
                    "WHERE marketplace_licenses.company_id = entry.company_id::bigint " \
                    "AND capacity_meter_reports.receipts ->> marketplace_licenses.license_arn " \
                    "NOT IN ('', '#{Billing::Meter::AwsMarketplaceSaas::DISPUTED}'))"

    # A cancellation's two events, and the ledger, can each hold AWS's receipt for
    # the same hour, so the ones just before the range are read to tell a repeat.
    RECEIPTS_REPEAT_WITHIN = 1.day

    # `during`: the hours counted, a range of times that may be endless.
    def initialize(during:)
      @during = during
    end

    # { [ company_id, "2026-10-14" ] => { billed_stripe_seconds: …, billed_aws_seconds: … } }
    def by_company_and_day
      billed = Hash.new { |days, key| days[key] = COLUMNS.index_with(0) }
      add_ledger(billed, :billed_stripe_seconds, stripe_ledger)
      add_ledger(billed, :billed_aws_seconds, ledger(Billing::Meter::AwsMarketplaceSaas).where(AWS_RECEIPTED))
      add_final_stripe_usage(billed)
      add_final_aws_usage(billed)
      billed
    end

    private

    def ledger(meter)
      CapacityMeterReport.where(period_start: @during, provider: meter.provider).joins(LEDGER_ENTRY)
    end

    def stripe_ledger = ledger(Billing::Meter::Stripe).where(STRIPE_RECEIPTED)

    def add_ledger(billed, column, scope)
      scope.group(COMPANY, DAY).pluck(COMPANY, DAY, Arel.sql("ROUND(SUM(entry.seconds::numeric))::bigint"))
           .each { |company_id, date, seconds| billed[[ company_id, date.iso8601 ]][column] += seconds }
    end

    # What a cancelled card's final invoice took (Billing::FinalUsage). It sends
    # the last closed hour again in case the meter had not, under the same
    # identifier, so an hour the ledger counts is not counted twice.
    def add_final_stripe_usage(billed)
      usage = final_stripe_usage
      return if usage.empty?

      in_ledger = stripe_ledger.where(period_start: usage.keys.map(&:last).uniq)
                               .pluck(COMPANY, :period_start).to_set { |company_id, hour| [ company_id, hour.to_i ] }
      usage.each do |(company_id, hour), seconds|
        next if in_ledger.include?([ company_id, hour.to_i ])

        billed[[ company_id, hour.to_date.iso8601 ]][:billed_stripe_seconds] += seconds
      end
    end

    # Only once Stripe's meter showed it all. Stripe keeps the first event of an
    # hour, so of two cancellations in one hour the first counts.
    def final_stripe_usage
      BillingCancellation.where(settlement_state: "settled", settled_at: @during.begin..).order(:id)
                         .each_with_object({}) do |cancellation, usage|
        cancellation.final_usage_by_hour.each do |hour, seconds|
          usage[[ cancellation.company_id, hour ]] ||= seconds if @during.cover?(hour)
        end
      end
    end

    # What Billing::MarketplaceFinalMeter sent as a licence closed, in whole
    # minutes on the day of the event: its receipts do not say which of the last
    # two hours each is for. AWS answers a repeated hour with the receipt it
    # already gave, so each receipt counts once, and not if the ledger has it.
    def add_final_aws_usage(billed)
      since = @during.begin - RECEIPTS_REPEAT_WITHIN
      events = MarketplaceSubscriptionEvent.where(occurred_at: since..).where("metered_receipts <> '{}'")
                                           .joins(:marketplace_license)
                                           .where.not(marketplace_licenses: { company_id: nil }).in_order
                                           .pluck("marketplace_licenses.company_id", :occurred_at, :metered_receipts)
      return if events.empty?

      counted = CapacityMeterReport.where(period_start: since.., provider: Billing::Meter::AwsMarketplaceSaas.provider)
                                   .pluck(:receipts).flat_map(&:values).to_set
      events.each do |company_id, occurred_at, receipts|
        receipts.each do |receipt, minutes|
          next unless counted.add?(receipt) && @during.cover?(occurred_at)

          billed[[ company_id, occurred_at.utc.to_date.iso8601 ]][:billed_aws_seconds] += minutes.to_i * 60
        end
      end
    end
  end
end

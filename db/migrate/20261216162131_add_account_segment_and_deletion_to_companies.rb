# frozen_string_literal: true

# Who an account is (a customer, one of ours, a partner), when it first paid, and
# when a company marked for deletion goes (docs/design/account-segments-and-deletion.md).
#
# `first_paid_at` is filled once here from what the database already holds: a
# Stripe subscription id is only ever cleared by the move to AWS Marketplace,
# which leaves the licence behind, so between them they name every company that
# ever subscribed. A company subscribed through Stripe gets the earliest moment
# the billing log saw it running, or its creation where the log is younger than
# it; one through AWS gets the day its licence was confirmed. The SQL is its own,
# so a later change to a model cannot change what it does. Prints one count.
class AddAccountSegmentAndDeletionToCompanies < ActiveRecord::Migration[8.1]
  SUBSCRIBED_THROUGH_STRIPE = <<~SQL.squish
    (
      companies.stripe_subscription_id IS NOT NULL
      OR companies.billing_block_reason IN ('canceled', 'payment_failed')
      OR EXISTS (SELECT 1 FROM billing_cancellations b WHERE b.company_id = companies.id)
    )
  SQL

  FIRST_RUNNING = <<~SQL.squish
    (SELECT MIN(c.occurred_at) FROM company_billing_state_changes c
     WHERE c.company_id = companies.id AND c.billing_state = 'active')
  SQL

  FIRST_LICENCE = <<~SQL.squish
    (SELECT MIN(m.subscribed_at) FROM marketplace_licenses m
     WHERE m.company_id = companies.id AND m.subscribed_at IS NOT NULL)
  SQL

  def up
    add_column :companies, :account_segment, :string, null: false, default: "customer"
    add_column :companies, :first_paid_at, :datetime
    add_column :companies, :deletion_due_at, :datetime
    add_column :companies, :deletion_restored_at, :datetime

    filled = execute(<<~SQL.squish).cmd_tuples
      UPDATE companies
      SET first_paid_at = LEAST(
        #{FIRST_LICENCE},
        CASE WHEN #{SUBSCRIBED_THROUGH_STRIPE} THEN COALESCE(#{FIRST_RUNNING}, companies.created_at) END
      )
      WHERE #{SUBSCRIBED_THROUGH_STRIPE} OR #{FIRST_LICENCE} IS NOT NULL
    SQL
    say "companies that ever paid: #{filled}"
  end

  def down
    remove_column :companies, :deletion_restored_at
    remove_column :companies, :deletion_due_at
    remove_column :companies, :first_paid_at
    remove_column :companies, :account_segment
  end
end

# frozen_string_literal: true

require "test_helper"

# Request-level authorization matrix for the billing tab and its controls.
#
# Policies: Web::Company::BillingPolicy => client_admin? (owners are admins too; never an agency's person)
#   Web::Company::BillingCancellationsPolicy => owner?
#   Web::Company::{BillingCheckouts,BillingInvoicePayments}Policy => !read_only?
#   (anyone who can change anything may pay; reading the tab is the admins',
#   cancelling the owners')
#
# Unscoped, like settings#update: a foreign admin acts on THEIR own company, so
# both companies are paying and Stripe answers for both.
class Web::Company::BillingAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  ADMINS_ONLY_READ = { company_owner: :allowed_read, admin: :allowed_read, foreign_admin: :allowed_read,
                       owner: :denied, collaborator: :denied, viewer: :denied, stranger: :denied }.freeze
  OWNERS_ONLY_WRITE = { company_owner: :allowed_write, foreign_owner: :allowed_write,
                        admin: :denied, foreign_admin: :denied,
                        owner: :denied, collaborator: :denied, viewer: :denied, stranger: :denied }.freeze
  WRITERS = { company_owner: :allowed_write, admin: :allowed_write, foreign_admin: :allowed_write,
              owner: :allowed_write, collaborator: :allowed_write, stranger: :allowed_write,
              viewer: :denied }.freeze

  setup do
    setup_company_authz_personas
    add_company_owner_personas
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @client = FakeStripeClient.new
    Billing::StripeClient.stubs(:new).returns(@client)
    [ @company, @foreign_company ].each do |company|
      company.update!(stripe_customer_id: "cus_#{company.id}", stripe_subscription_id: "sub_#{company.id}",
                      billing_period_starts_at: 10.days.ago, billing_period_ends_at: 20.days.from_now)
      @client.add_subscription(id: company.stripe_subscription_id)
    end
  end

  teardown { teardown_authz }

  test "the billing tab is for admins, owners among them" do
    assert_role_matrix(ADMINS_ONLY_READ, transport: :web) { get company_settings_billing_path }
  end

  test "cancelling is for owners" do
    assert_role_matrix(OWNERS_ONLY_WRITE, transport: :web) { post company_billing_cancellation_path }
  end

  test "resuming is for owners" do
    assert_role_matrix(OWNERS_ONLY_WRITE, transport: :web) { delete company_billing_cancellation_path }
  end

  test "paying the open invoice is for everyone who can change anything" do
    [ @company, @foreign_company ].each do |company|
      company.update!(billing_state: "blocked", billing_block_reason: "payment_failed",
                      billing_unpaid_invoice_url: "https://invoice.stripe.test/#{company.id}")
    end

    # 409 + X-Inertia-Location for the allowed: the invoice is on Stripe's domain.
    assert_role_matrix(WRITERS, transport: :web, allowed_status: :conflict) do
      post company_billing_invoice_payment_path, headers: { "X-Inertia" => "true" }
    end
  end
end

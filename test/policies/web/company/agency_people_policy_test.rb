# frozen_string_literal: true

require "test_helper"

# An agency's person holds a role in a client (docs/design/agency-partners.md §6.4),
# but whatever that role, the client's money, workers, people and way in stay
# with the client's own people.
class Web::Company::AgencyPeoplePolicyTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @client_owner = create(:user, :owner, :onboarding_completed, company: @company)
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @company)
    @agency_admin = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
    @agency_admin_row = CompanyMembership.find_by!(user: @agency_admin, company: @company)
  end

  def policy(klass, user, params = {})
    klass.new(BaseContext.new(user, ActionController::Parameters.new(params), company: @company), nil)
  end

  test "an agency's admin works in the client but cannot touch its billing, workers, sign-in or people" do
    assert_predicate @agency_admin_row, :admin?

    refusals = {
      Web::Company::SettingsPolicy => :manage_capacity?,
      Web::Company::BillingPolicy => :show?,
      Web::Company::BillingCheckoutsPolicy => :create?,
      Web::Company::BillingInvoicePaymentsPolicy => :create?,
      Web::Company::BillingCancellationsPolicy => :create?,
      Web::Company::AuthPoliciesPolicy => :update?,
      Web::Company::IdentityProvidersPolicy => :create?,
      Web::Company::DomainVerificationsPolicy => :create?,
      Web::Company::MembersPolicy => :create?,
      Web::Company::AgencyRequestsPolicy => :accept?
    }

    refusals.each do |klass, action|
      assert policy(klass, @client_owner).public_send(action), "#{klass}##{action} should allow the client's owner"
      assert_not policy(klass, @agency_admin).public_send(action), "#{klass}##{action} should refuse the agency's admin"
    end
  end

  test "the client's owner sees the partner but cannot change or remove the agency's people" do
    assert policy(Web::Company::PartnersPolicy, @client_owner).show?

    params = { id: @agency_admin.id, user: { role: "viewer" } }
    assert_not policy(Web::Company::MembersPolicy, @client_owner, params).update?
    assert_not policy(Web::Company::MembersPolicy, @client_owner, params).destroy?
    assert_not policy(Web::Company::MembershipsPolicy, @agency_admin, id: @agency_admin_row.id).destroy?
  end
end

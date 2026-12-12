# frozen_string_literal: true

require "test_helper"

class Web::Company::PagesPolicyTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
  end

  def policy_for(user)
    Web::Company::PagesPolicy.new(BaseContext.new(user, ActionController::Parameters.new, company: @company), nil)
  end

  test "every role of the company's own people lists and opens its shared pages" do
    %i[owner admin employee].each do |role|
      user = create(:user, role, :onboarding_completed, company: @company)
      assert policy_for(user).index?, role
      assert policy_for(user).open?, role
    end
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
    assert policy_for(viewer).open?
  end

  test "an agency's person, whatever the role, and someone outside the company see none" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @company)
    agency_admin = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
    outsider = create(:user, :employee, :onboarding_completed, company: create(:company))

    [ agency_admin, outsider ].each do |user|
      assert_not policy_for(user).index?
      assert_not policy_for(user).open?
    end
  end
end

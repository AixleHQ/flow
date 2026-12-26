# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261226132112_settle_product_tour_for_existing_members")

class SettleProductTourForExistingMembersTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @onboarded_at = 20.days.ago.change(usec: 0)
  end

  def migrate
    SettleProductTourForExistingMembers.new.tap { |m| m.suppress_messages { m.up } }
  end

  def member(role = "employee", **attributes)
    create(:company_membership, user: create(:user), company: @company, role: role,
                                onboarding_state: "completed", onboarding_completed_at: @onboarded_at, **attributes)
  end

  def tour_times(membership)
    membership.reload.values_at(:product_tour_a_finished_at, :product_tour_b_finished_at)
  end

  test "a member who owns, joined or opens a project by role has finished both tours" do
    owner = member
    collaborator = member("viewer")
    admin = member("admin")
    project = create(:project, company: @company, owner: owner.user)
    create(:project_collaborator, project: project, user: collaborator.user)

    migrate

    [ owner, collaborator, admin ].each do |membership|
      assert_equal [ @onboarded_at, @onboarded_at ], tour_times(membership)
      assert_not membership.getting_started_pending?
    end
  end

  test "a member with no project of their own is shown the tour, whatever projects others have" do
    project_owner = member("owner")
    create(:project, company: @company, owner: project_owner.user, visibility: "company_owners")
    employee = member
    admin = member("admin")
    elsewhere = member
    other_company = create(:company)
    create(:company_membership, user: elsewhere.user, company: other_company)
    create(:project, company: other_company, owner: elsewhere.user)

    migrate

    [ employee, admin, elsewhere ].each { |membership| assert membership.reload.getting_started_pending? }
  end

  test "a member with no project whom the first backfill marked as finished is shown the tour" do
    marked = member(product_tour_a_finished_at: @onboarded_at, product_tour_b_finished_at: @onboarded_at)

    migrate

    assert_equal [ nil, nil ], tour_times(marked)
  end

  test "a tour the member finished or turned down keeps its time, with or without a project" do
    finished_at = 2.days.ago.change(usec: 0)
    without_project = member(product_tour_a_finished_at: finished_at)
    with_project = member(product_tour_a_finished_at: finished_at)
    create(:project, company: @company, owner: with_project.user)

    migrate

    assert_equal [ finished_at, nil ], tour_times(without_project)
    assert_equal [ finished_at, @onboarded_at ], tour_times(with_project)
  end

  test "an agency's staff in a client company keep the mark they were given" do
    staff = member(agency_id: create(:agency).id,
                   product_tour_a_finished_at: @onboarded_at, product_tour_b_finished_at: @onboarded_at)

    migrate

    assert_equal [ @onboarded_at, @onboarded_at ], tour_times(staff)
  end

  test "a member still onboarding is left alone" do
    onboarding = create(:company_membership, user: create(:user), company: @company, onboarding_state: "step2")
    create(:project, company: @company, owner: onboarding.user)

    migrate

    assert_equal [ nil, nil ], tour_times(onboarding)
  end
end

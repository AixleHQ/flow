# frozen_string_literal: true

require "test_helper"

class SessionConcurrencyLimitTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
  end

  # A reservation, as a project limit was before the split: a cap and a
  # guarantee of the same number.
  def limit_for(project, sessions)
    SessionConcurrencyLimit.new(scope_type: "Project", scope_id: project.id,
                                max_sessions: sessions, guaranteed_sessions: sessions)
  end

  def marketplace!
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::AWS_MARKETPLACE))
  end

  def allocation(excluding: nil)
    SessionConcurrencyAllocation.new(company_id: @company.id, excluding: excluding)
  end

  # Every path that writes a company's limit lands here, the admin's
  # Session concurrency limits page included.
  test "a company on the trial keeps one worker, whoever asks" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @company.update!(billing_state: "trialing")

    error = assert_raises(ActiveRecord::RecordInvalid) { SessionConcurrencyLimit.set!(scope: @company, max_sessions: 5) }
    assert_match(/tick Managed by Aixle/, error.message)
    assert_equal 1, SessionConcurrencyLimit.for_company(@company.id)

    @company.update!(managed_by_aixle: true)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 5)
    assert_equal 5, SessionConcurrencyLimit.for_company(@company.id)
  end

  test "only Project and Company are scopes" do
    limit = SessionConcurrencyLimit.new(scope_type: "User", scope_id: @user.id, max_sessions: 2)

    assert_not limit.valid?
    assert_includes limit.errors[:scope_type].to_sentence, "is not included"
  end

  # Only a guarantee takes workers out of the company (#380, UC-1.5).
  test "a project's maximum takes nothing from the company, its guarantee does" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)
    other = create(:project, owner: @user, company: @company)
    SessionConcurrencyLimit.set!(scope: other, max_sessions: 4, guaranteed_sessions: 3)

    cap_only = SessionConcurrencyLimit.new(scope_type: "Project", scope_id: @project.id, max_sessions: 4)
    assert cap_only.valid?, cap_only.errors.full_messages.to_sentence

    too_much = SessionConcurrencyLimit.new(scope_type: "Project", scope_id: @project.id, guaranteed_sessions: 2)
    assert_not too_much.valid?
    assert_match(/at most 1/, too_much.errors[:guaranteed_sessions].to_sentence)
  end

  test "a guarantee cannot exceed the project's own maximum (UC-1.6)" do
    row = SessionConcurrencyLimit.new(scope_type: "Project", scope_id: @project.id,
                                      max_sessions: 2, guaranteed_sessions: 3)

    assert_not row.valid?
    assert_match(/more than the maximum of 2/, row.errors[:guaranteed_sessions].to_sentence)
  end

  test "a project row sets at least one number, and a company row only a maximum" do
    empty = SessionConcurrencyLimit.new(scope_type: "Project", scope_id: @project.id)
    assert_not empty.valid?

    guarantee_only = SessionConcurrencyLimit.new(scope_type: "Project", scope_id: @project.id, guaranteed_sessions: 2)
    assert guarantee_only.valid?, guarantee_only.errors.full_messages.to_sentence

    company = SessionConcurrencyLimit.new(scope_type: "Company", scope_id: @company.id,
                                          max_sessions: 4, guaranteed_sessions: 2)
    assert_not company.valid?
    assert_not SessionConcurrencyLimit.new(scope_type: "Company", scope_id: @company.id).valid?
  end

  test "one number given alone to set! is a reservation of it" do
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 3)
    row = SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: @project.id)
    assert_equal [ 3, 3 ], [ row.max_sessions, row.guaranteed_sessions ]

    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 5, guaranteed_sessions: nil)
    assert_equal [ 5, nil ], [ row.reload.max_sessions, row.guaranteed_sessions ]
  end

  test "with no company limit a project may be given any positive limit" do
    limit = limit_for(@project, 500)

    assert limit.valid?, limit.errors.full_messages.to_sentence
  end

  test "explicit project limits are allocated out of their company's limit" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 10)
    other = create(:project, owner: @user, company: @company)
    SessionConcurrencyLimit.set!(scope: other, max_sessions: 7)

    assert limit_for(@project, 3).valid?, "the company limit is a budget, and 3 is what is left of it"

    refused = limit_for(@project, 4)
    assert_not refused.valid?
    assert_match(/at most 3/, refused.errors[:guaranteed_sessions].to_sentence)
  end

  # Otherwise raising a project from 4 to 5 would be refused by its own 4.
  test "a project's own current allocation is not counted against changing it" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 10)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 10)

    existing = SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: @project.id)
    existing.assign_attributes(max_sessions: 9, guaranteed_sessions: 9)

    assert existing.valid?, existing.errors.full_messages.to_sentence
  end

  # The whole point of moving the budget down a tier: what another customer has
  # reserved is not spent out of this one's capacity, and never was theirs to see.
  test "another company's reservations do not touch this company's budget" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)
    rival = create(:user, :with_company)
    rival_company = rival.companies.first
    SessionConcurrencyLimit.set!(scope: rival_company, max_sessions: 4)
    elsewhere = create(:project, owner: rival, company: rival_company, name: "Rival Gateway")
    SessionConcurrencyLimit.set!(scope: elsewhere, max_sessions: 4)

    allowed = limit_for(@project, 4)

    assert allowed.valid?, allowed.errors.full_messages.to_sentence
  end

  test "the refusal says what the company has and what is left" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 4)
    mine = create(:project, owner: @user, company: @company)
    SessionConcurrencyLimit.set!(scope: mine, max_sessions: 4)

    refused = limit_for(@project, 2)

    assert_not refused.valid?
    message = refused.errors[:guaranteed_sessions].to_sentence
    assert_match(/company's 4 workers/, message)
    assert_match(/4 of 4/, message)
  end

  test "a breakdown names the company's own projects" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 20)
    mine = create(:project, owner: @user, company: @company, name: "Gateway")
    SessionConcurrencyLimit.set!(scope: mine, max_sessions: 3)
    rival = create(:user, :with_company)
    theirs = create(:project, owner: rival, company: rival.companies.first)
    SessionConcurrencyLimit.set!(scope: theirs, max_sessions: 5)

    breakdown = allocation.breakdown(viewer: @user)

    assert_equal [ "Gateway" ], breakdown.map { |a| a[:name] }
    assert_equal [ 3 ], breakdown.map { |a| a[:max_sessions] }
  end

  test "a breakdown names a project hidden from the viewer for its owner" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 20)
    colleague = create(:user, :employee, company: @company, name: "Kim Lee")
    sandbox = create(:project, owner: colleague, company: @company, name: "Sandbox", visibility: "private")
    SessionConcurrencyLimit.set!(scope: sandbox, max_sessions: 2)

    assert_equal [ "Private project · Kim Lee" ], allocation.breakdown(viewer: @user).map { |a| a[:name] }
    assert_equal [ "Sandbox" ], allocation.breakdown(viewer: colleague).map { |a| a[:name] }
  end

  test "a fully allocated company leaves nothing rather than a negative number" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 5)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 5)

    assert_equal 0, allocation.available
  end

  test "no company limit means no budget to be left of" do
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 5)

    assert_nil allocation.available
  end

  # A downgrade of what a customer pays for must not be blocked by how they
  # divided it among projects.
  test "a company may be lowered below its own projects' reservations" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 10)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 8)

    row = SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id)
    row.max_sessions = 3

    assert row.valid?, row.errors.full_messages.to_sentence
  end

  test "over-commitment is reported rather than refused" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 10)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 3)
    other = create(:project, owner: @user, company: @company)
    SessionConcurrencyLimit.set!(scope: other, max_sessions: 2)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 3)

    overcommitted = SessionConcurrencyLimit.overcommitted_companies

    assert_equal [ { company_id: @company.id, limit: 3, reserved: 5 } ], overcommitted
  end

  # The metered quantity is the peak the installation offered during an hour, so
  # every move of a company limit has to leave a trace an hourly job can replay.
  test "setting a company limit records what it became" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    change = CompanyCapacityChange.where(company_id: @company.id).last
    assert_equal 12, change.max_sessions
  end

  test "removing a company limit records that it is gone" do
    @company.update!(managed_by_aixle: true)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id).destroy

    assert_nil CompanyCapacityChange.where(company_id: @company.id).last.max_sessions
  end

  # Unlimited is never metered, so where we host it is free, and free is only for
  # a company we carry. Every path that clears a limit — the admin form, the admin
  # list of limits, the console — ends here.
  test "where we host, a company that pays cannot be left unlimited" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)
    row = SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id)

    assert_not row.destroy

    assert_equal 12, SessionConcurrencyLimit.for_company(@company.id)
    assert_match(/only a company managed by Aixle/, row.errors.full_messages.to_sentence)
  end

  test "where we host, a company we carry may run unlimited" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @company.update!(managed_by_aixle: true)
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 12)

    assert SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id).destroy

    assert_nil SessionConcurrencyLimit.for_company(@company.id)
  end

  test "in an AWS Marketplace installation a company has at least three workers" do
    marketplace!
    row = SessionConcurrencyLimit.new(scope_type: "Company", scope_id: @company.id, max_sessions: 2)

    assert_not row.valid?
    assert_equal [ "must be at least 3 in an AWS Marketplace installation" ], row.errors[:max_sessions]

    row.max_sessions = 3

    assert row.valid?, row.errors.full_messages.to_sentence
  end

  test "the minimum binds a company, not the reservations drawn from it" do
    marketplace!
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 3)

    assert limit_for(@project, 1).valid?
  end

  test "a company given fewer workers before the minimum keeps them until its number changes" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 2)
    marketplace!
    row = SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: @company.id)

    assert row.update(max_sessions: "2"), row.errors.full_messages.to_sentence
    assert_not row.update(max_sessions: 1)
    assert_equal 2, row.reload.max_sessions
  end

  test "outside AWS Marketplace a company may run on one worker" do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))

    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 1)

    assert_equal 1, SessionConcurrencyLimit.for_company(@company.id)
  end

  test "a project limit is not a company capacity change" do
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 3)

    assert_empty CompanyCapacityChange.all
  end

  test "a company within its reservations is not reported" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 10)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 4)

    assert_empty SessionConcurrencyLimit.overcommitted_companies
  end
end

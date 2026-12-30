# frozen_string_literal: true

require "test_helper"

# When Flow suggests adding workers, and what it suggests
# (docs/design/worker-priorities.md §8, use cases UC-5.1 to UC-5.9 and UC-5.12).
class AddWorkersPromptTest < ActiveSupport::TestCase
  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @company = create(:company)
    @admin = create(:user, :owner, :onboarding_completed, company: @company)
    @project = create(:project, company: @company, owner: @admin)
    with_company_limit(@company, 1)
    enqueue
    SessionAdmissionService.drain!
  end

  def enqueue(project = @project)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @admin, project: project))
  end

  def membership(user = @admin) = user.company_memberships.find_by!(company: @company)

  def prompt(user = @admin)
    AddWorkersPrompt.new(company: @company, membership: membership(user))
                    .for_company(SessionAdmissionForecast.new(@company.id))
  end

  test "UC-5.1: an owner of a company that pays by card is sent to add a worker once a session has waited 5 minutes" do
    travel_to(6.minutes.ago) { enqueue }

    assert_equal({ kind: "card", listing_url: nil }, prompt)
  end

  test "UC-5.2: a shorter wait suggests nothing" do
    travel_to(3.minutes.ago) { enqueue }

    assert_nil prompt
  end

  test "the deployment sets how long a wait suggests adding workers" do
    Settings.session_admission.stubs(:add_workers_prompt_minutes).returns(2)
    travel_to(3.minutes.ago) { enqueue }

    assert_equal "card", prompt[:kind]
  end

  test "UC-5.3: a project at its maximum suggests nothing, however long it waits" do
    with_company_limit(@company, 4)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: 1, guaranteed_sessions: nil)
    travel_to(1.hour.ago) { enqueue }

    assert_equal [ "project_max" ], SessionAdmissionForecast.new(@company.id).waiting.map(&:cause)
    assert_nil prompt
  end

  test "UC-5.3: workers kept for other projects suggest nothing" do
    with_company_limit(@company, 2)
    support = create(:project, company: @company, owner: @admin, name: "Support")
    SessionConcurrencyLimit.set!(scope: support, max_sessions: nil, guaranteed_sessions: 1)
    travel_to(1.hour.ago) { enqueue }

    assert_equal [ "guaranteed_elsewhere" ], SessionAdmissionForecast.new(@company.id).waiting.map(&:cause)
    assert_nil prompt
  end

  test "UC-5.4: an owner on the free trial is sent to add a card" do
    @company.update!(billing_state: "trialing")
    travel_to(6.minutes.ago) { enqueue }

    assert_equal "trial", prompt[:kind]
  end

  test "UC-5.5: an owner paying through AWS Marketplace is sent to the listing" do
    @company.update_columns(billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE)
    travel_to(6.minutes.ago) { enqueue }

    assert_equal({ kind: "aws_marketplace", listing_url: Billing::MarketplaceListing.listing_url }, prompt)
  end

  test "UC-5.6: anyone but an owner is asked to ask an owner" do
    employee = create(:user, :employee, :onboarding_completed, company: @company)
    admin = create(:user, :admin, :onboarding_completed, company: @company)
    travel_to(6.minutes.ago) { enqueue }

    assert_equal "ask_owner", prompt(employee)[:kind]
    assert_equal "ask_owner", prompt(admin)[:kind]
  end

  test "UC-5.7: a company we carry is never asked to buy workers" do
    @company.update!(managed_by_aixle: true)
    travel_to(6.minutes.ago) { enqueue }

    assert_nil prompt
  end

  test "UC-5.9: nothing is suggested outside SaaS" do
    travel_to(6.minutes.ago) { enqueue }
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))

    assert_nil prompt
  end

  test "a session's own screen suggests it only while that session waits for the company's workers" do
    capped = create(:project, company: @company, owner: @admin, name: "Capped")
    with_company_limit(@company, 2)
    SessionConcurrencyLimit.set!(scope: capped, max_sessions: 1, guaranteed_sessions: nil)
    enqueue(capped)
    SessionAdmissionService.drain!
    full = travel_to(6.minutes.ago) { enqueue }
    at_max = enqueue(capped)
    forecast = SessionAdmissionForecast.new(@company.id)
    prompts = AddWorkersPrompt.new(company: @company, membership: membership)

    assert_equal "card", prompts.for_session(forecast, full.terminal_session)[:kind]
    assert_nil prompts.for_session(forecast, at_max.terminal_session)
  end

  test "UC-5.12: a period's report suggests it for a wait of 5 minutes or more, and never for a company we carry" do
    prompts = AddWorkersPrompt.new(company: @company, membership: membership)

    assert_equal "card", prompts.for_past_waits(5.minutes.to_i)[:kind]
    assert_nil prompts.for_past_waits(4.minutes.to_i)
    assert_nil prompts.for_past_waits(nil)

    @company.update!(managed_by_aixle: true)

    assert_nil prompts.for_past_waits(1.hour.to_i)
  end
end

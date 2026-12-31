# frozen_string_literal: true

require "test_helper"

class Web::Agency::DashboardTest < ActionDispatch::IntegrationTest
  setup do
    enable_agencies!
    @agency = create(:agency)
    @admin = create(:agency_membership, :admin, :all_clients,
                    agency: @agency, user: create(:user, password: AuthHelper::TEST_PASSWORD)).user
    @client = create(:company)
    @owner = create(:user, company: @client)
  end

  def oct(day, hour = 0) = Time.utc(2026, 10, day, hour)

  # Ended attachments go first: a live one forbids another.
  def attach(*spans)
    spans.each do |starts_at, ends_at|
      create(:agency_attachment, agency: @agency, company: @client, starts_at: starts_at, ends_at: ends_at,
                                 ended_reason: ends_at && "ended_by_operator")
    end
    # A live client too, so that the person has a company to sign in to.
    create(:agency_attachment, agency: @agency, company: create(:company), starts_at: oct(1))
    Agencies::AccessSync.for_agency(@agency)
    sign_in_as(@admin)
  end

  def project(name = "Alpha") = create(:project, company: @client, owner: @owner, name: name)

  def admission(project, at:, wait: 0.minutes)
    pool = SessionAdmissionPool.find_or_create_by!(key: "project:#{project.id}") do |p|
      p.limit = 4
      p.policy_revision = 1
    end
    session = create(:terminal_session, :agent_session, project: project, user: project.owner)
    SessionAdmission.create!(terminal_session: session, session_admission_pool: pool,
                             created_at: at, admitted_at: at + wait)
  end

  def get_waits(from, to)
    get agency_dashboard_waits_path(agency_slug: @agency.slug, format: :json), params: { from: from, to: to }
  end

  def get_breakdown(from, to, **params)
    get agency_dashboard_company_path(agency_slug: @agency.slug, id: @client.id, format: :json),
        params: { from: from, to: to, **params }
  end

  def sessions_in_hours_of(day, time_zone:)
    get agency_dashboard_company_hours_path(agency_slug: @agency.slug, id: @client.id, format: :json),
        params: { from: "2026-10-01", to: "2026-10-31", day: day, time_zone: time_zone }

    assert_response :success
    response.parsed_body["hours"].sum { |hour| hour["sessions"] }
  end

  def client_p95 = response.parsed_body.find { |row| row["companyId"] == @client.id }&.fetch("p95")

  test "the p95 of a client that joined mid-range counts its own days" do
    attach([ oct(20), nil ])
    alpha = project
    admission(alpha, at: oct(5, 10), wait: 40.minutes)
    admission(alpha, at: oct(21, 10), wait: 1.minute)

    get_waits("2026-10-01", "2026-10-31")

    assert_response :success
    assert_equal 60, client_p95
  end

  test "a former client has no p95 for the days after it left" do
    attach([ oct(1), oct(10, 12) ])
    admission(project, at: oct(20, 10), wait: 1.minute)

    get_waits("2026-10-15", "2026-10-31")

    assert_response :success
    assert_nil client_p95
  end

  test "the first hours of a day hold the agency's clients alone, and only on their days" do
    attach([ oct(1), oct(10, 12) ])
    [ @client, create(:company) ].product([ oct(9, 9), oct(9, 18), oct(20, 9) ]) do |company, at|
      CompanyUsageHour.create!(company: company, period_start: at, billing_class: "paying", computed_at: at + 70.minutes)
    end

    get agency_dashboard_first_hours_path(agency_slug: @agency.slug, format: :json), params: { day: "2026-10-09", hours: 18 }

    assert_response :success
    assert_equal [ [ @client.id, 1 ] ], response.parsed_body["days"].map { |row| row.values_at("companyId", "hours") }
    assert_equal [], response.parsed_body["agencyCosts"]

    get agency_dashboard_first_hours_path(agency_slug: @agency.slug, format: :json), params: { day: "2026-10-20", hours: 18 }

    assert_empty response.parsed_body["days"]
  end

  test "the breakdown of a client that left and came back skips the days between" do
    attach([ oct(1), oct(5) ], [ oct(20), nil ])
    alpha = project
    beta = project("Beta")
    admission(alpha, at: oct(3, 10))
    admission(beta, at: oct(12, 10))
    admission(alpha, at: oct(22, 10))

    get_breakdown("2026-10-01", "2026-10-31")

    assert_response :success
    assert_equal 2, response.parsed_body.dig("waits", "sessions")
    assert_equal [ "Alpha" ], response.parsed_body["projects"].pluck("name")
  end

  test "a range wholly between two attachments is refused" do
    attach([ oct(1), oct(5) ], [ oct(20), nil ])
    admission(project, at: oct(12, 10))

    get_breakdown("2026-10-08", "2026-10-15")

    assert_response :bad_request
    assert_equal "invalid_date_range", response.parsed_body["code"]

    get agency_dashboard_company_hours_path(agency_slug: @agency.slug, id: @client.id, format: :json),
        params: { from: "2026-10-08", to: "2026-10-15", day: "2026-10-12" }

    assert_response :bad_request
    assert_equal "invalid_date_range", response.parsed_body["code"]

    get_waits("2026-10-08", "2026-10-15")

    assert_response :success
    assert_nil client_p95
  end

  test "every day the breakdown lists opens into its hours, whatever the viewer's time zone" do
    attach([ oct(1), oct(10, 23) ], [ oct(20), nil ])
    alpha = project
    admission(alpha, at: oct(10, 20))
    admission(alpha, at: oct(15, 12))
    admission(alpha, at: oct(20, 2))

    { "Asia/Tokyo" => %w[2026-10-11 2026-10-20], "America/New_York" => %w[2026-10-10 2026-10-19] }.each do |zone, days|
      get_breakdown("2026-10-01", "2026-10-31", time_zone: zone)
      assert_equal days, response.parsed_body["days"].pluck("day"), zone

      days.each { |day| assert_equal 1, sessions_in_hours_of(day, time_zone: zone), "#{day} in #{zone}" }
    end
    assert_equal 0, sessions_in_hours_of("2026-10-15", time_zone: "UTC")
  end

  test "a client that left and came back on one day is counted once" do
    attach([ oct(1), oct(10, 9) ], [ oct(10, 11), nil ])
    alpha = project
    admission(alpha, at: oct(10, 8), wait: 1.minute)
    admission(alpha, at: oct(10, 12), wait: 1.minute)

    get_waits("2026-10-01", "2026-10-31")

    assert_response :success
    assert_equal 60, client_p95

    get_breakdown("2026-10-01", "2026-10-31")

    assert_response :success
    assert_equal 2, response.parsed_body.dig("waits", "sessions")
  end
end

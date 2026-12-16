# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261216131310_make_terminal_sessions_company_id_not_null")

class MakeTerminalSessionsCompanyIdNotNullTest < ActiveSupport::TestCase
  class ErrorCollector
    attr_reader :reports

    def initialize = @reports = []

    def report(error, handled:, severity:, context:, source: nil)
      @reports << { error: error, handled: handled, severity: severity, context: context, source: source }
    end
  end

  setup do
    connection.change_column_null :terminal_sessions, :company_id, true
    @reports = ErrorCollector.new
    Rails.error.subscribe(@reports)
  end

  teardown { Rails.error.unsubscribe(@reports) }

  def connection = ActiveRecord::Base.connection

  def nullable? = connection.columns(:terminal_sessions).find { |c| c.name == "company_id" }.null

  def check_constraints
    connection.select_values("SELECT conname FROM pg_constraint WHERE conrelid = 'terminal_sessions'::regclass AND contype = 'c'")
  end

  def migrate(direction = :up)
    MakeTerminalSessionsCompanyIdNotNull.new.tap { |m| m.suppress_messages { m.public_send(direction) } }
  end

  def session_without_company(**attrs)
    create(:terminal_session, **attrs).tap { |s| s.update_columns(company_id: nil) }
  end

  test "rows with a project get its company, then the column cannot be null" do
    user = create(:user)
    company = create(:company)
    create(:company_membership, company: company, user: user)
    project = create(:project, company: company, owner: user)
    session = session_without_company(project: project, user: user)
    # ALTER TABLE refuses to run while the test transaction still holds deferred foreign key checks.
    connection.execute("SET CONSTRAINTS ALL IMMEDIATE")

    migrate

    assert_equal project.company_id, session.reload.company_id
    assert_equal false, nullable? # rubocop:disable Minitest/RefuteFalse
    assert_empty @reports.reports
  end

  test "the temporary check constraint does not stay behind" do
    migrate

    assert_not_includes check_constraints, MakeTerminalSessionsCompanyIdNotNull::CONSTRAINT
  end

  test "rows that no project can place are reported to Sentry and the migration still finishes" do
    orphan = session_without_company(project: nil, user: create(:user))

    assert_nothing_raised { migrate }

    assert nullable?
    assert_nil orphan.reload.company_id
    report = @reports.reports.sole
    assert_equal MakeTerminalSessionsCompanyIdNotNull::ERROR_SOURCE, report[:source]
    assert_equal({ migration: "MakeTerminalSessionsCompanyIdNotNull" }, report[:context])
    assert_match(/\A1 terminal_sessions rows still have no company_id/, report[:error].message)
    assert_not_includes check_constraints, MakeTerminalSessionsCompanyIdNotNull::CONSTRAINT
  end

  test "a second run after success changes nothing" do
    migrate

    assert_nothing_raised { migrate }
    assert_equal false, nullable? # rubocop:disable Minitest/RefuteFalse
  end

  test "rolling back lets the column be null again" do
    migrate

    migrate(:down)

    assert nullable?
  end
end

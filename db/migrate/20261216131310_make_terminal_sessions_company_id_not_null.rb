# frozen_string_literal: true

# Every session belongs to a company: the model validates it and fills it from the
# project, and BackfillCompanyOnTerminalSessions filled the older rows. This puts the
# rule in the database as well, where code that skips the model (update_columns, raw
# SQL) cannot break it and where the (runner_id, company_id) foreign key gets a
# company to check.
#
# This is a safeguard, so a failure must not stop a release: any error, including
# rows that are still without a company, is reported to Sentry and the migration
# finishes with the column unchanged. Rails records the migration as run, so a failed
# attempt does not repeat on its own: fix the cause, then ship a new migration.
#
# Not one DDL transaction: each step commits alone, and a step that fails only leaves
# the column nullable.
class MakeTerminalSessionsCompanyIdNotNull < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  CONSTRAINT = "terminal_sessions_company_id_not_null"
  ERROR_SOURCE = "db.migration"
  # Taking the table lock queues every other query behind it, so give up early.
  LOCK_TIMEOUT = "5s"

  class Unfinished < StandardError; end

  def up
    backfill_from_project
    ensure_every_row_has_a_company
    add_check_without_scanning
    validate_check
    set_not_null
  rescue StandardError => e
    report(e)
  ensure
    drop_check if @check_added
  end

  def down
    change_column_null :terminal_sessions, :company_id, true
  end

  private

  def backfill_from_project
    say_with_time "Filling terminal_sessions.company_id from the project" do
      execute(<<~SQL).cmd_tuples
        UPDATE terminal_sessions
           SET company_id = projects.company_id
          FROM projects
         WHERE terminal_sessions.project_id = projects.id
           AND terminal_sessions.company_id IS NULL
      SQL
    end
  end

  def ensure_every_row_has_a_company
    left = select_value("SELECT COUNT(*) FROM terminal_sessions WHERE company_id IS NULL").to_i
    return if left.zero?

    raise Unfinished, "#{left} terminal_sessions rows still have no company_id; the column stays nullable"
  end

  def add_check_without_scanning
    with_lock_timeout do
      execute "ALTER TABLE terminal_sessions DROP CONSTRAINT IF EXISTS #{CONSTRAINT}"
      execute "ALTER TABLE terminal_sessions ADD CONSTRAINT #{CONSTRAINT} CHECK (company_id IS NOT NULL) NOT VALID"
    end
    @check_added = true
  end

  # Scans the table without blocking writes.
  def validate_check
    execute "ALTER TABLE terminal_sessions VALIDATE CONSTRAINT #{CONSTRAINT}"
  end

  # PostgreSQL skips the table scan when a validated CHECK already proves the column is not null.
  def set_not_null
    with_lock_timeout { change_column_null :terminal_sessions, :company_id, false }
  end

  def drop_check
    with_lock_timeout { execute "ALTER TABLE terminal_sessions DROP CONSTRAINT IF EXISTS #{CONSTRAINT}" }
  rescue StandardError => e
    report(e)
  end

  def with_lock_timeout
    transaction do
      execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
      yield
    end
  end

  def report(error)
    say "terminal_sessions.company_id was not made NOT NULL: #{error.message}"
    Rails.error.report(error, handled: true, severity: :error, source: ERROR_SOURCE,
                              context: { migration: self.class.name })
  end
end

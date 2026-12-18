# frozen_string_literal: true

# SET NOT NULL on its own scans the whole table under an ACCESS EXCLUSIVE lock. A validated
# CHECK (company_id IS NOT NULL) lets PostgreSQL skip that scan, and VALIDATE scans without
# blocking writes. While a step waits for the exclusive lock, every query on the table queues
# behind it, so each such step gives up after LOCK_TIMEOUT and tries again.
class MakeTerminalSessionsCompanyIdNotNull < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  CONSTRAINT = "terminal_sessions_company_id_not_null"
  LOCK_TIMEOUT = "3s"
  LOCK_ATTEMPTS = 5

  class RowsWithoutCompany < StandardError; end

  def up
    backfill_from_project
    refuse_rows_without_company
    with_lock_retries do
      execute "ALTER TABLE terminal_sessions DROP CONSTRAINT IF EXISTS #{CONSTRAINT}"
      execute "ALTER TABLE terminal_sessions ADD CONSTRAINT #{CONSTRAINT} CHECK (company_id IS NOT NULL) NOT VALID"
    end
    execute "ALTER TABLE terminal_sessions VALIDATE CONSTRAINT #{CONSTRAINT}"
    with_lock_retries do
      change_column_null :terminal_sessions, :company_id, false
      execute "ALTER TABLE terminal_sessions DROP CONSTRAINT #{CONSTRAINT}"
    end
  end

  def down
    with_lock_retries do
      execute "ALTER TABLE terminal_sessions DROP CONSTRAINT IF EXISTS #{CONSTRAINT}"
      change_column_null :terminal_sessions, :company_id, true
    end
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

  def refuse_rows_without_company
    left = select_value("SELECT COUNT(*) FROM terminal_sessions WHERE company_id IS NULL").to_i
    return if left.zero?

    raise RowsWithoutCompany,
          "#{left} terminal_sessions rows have no company_id and no project to take it from; " \
          "give them a company or delete them, then run this migration again"
  end

  def with_lock_retries
    attempt = 1
    begin
      transaction do
        execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
        yield
      end
    rescue ActiveRecord::LockWaitTimeout
      raise if attempt == LOCK_ATTEMPTS

      say "terminal_sessions is busy, trying again (attempt #{attempt} of #{LOCK_ATTEMPTS} timed out)"
      sleep attempt
      attempt += 1
      retry
    end
  end
end

# frozen_string_literal: true

# Counters of one session's calls to one tool (docs/design/session-tool-usage-analytics.md).
# Written only through SessionToolStats::Recorder, as one incrementing upsert, so Active
# Record validations do not run: every value is a non-negative delta added to a
# non-negative column. No argument and no result of a call is stored.
class SessionToolStat < ApplicationRecord
  extend Enumerize

  belongs_to :terminal_session
  belongs_to :step_run, optional: true

  enumerize :source, in: %i[platform], default: :platform

  # The rows of the sessions that worked on a board task's runs, found through the step
  # run stamped on each row when it was written.
  scope :for_board_task, ->(task) {
    joins(step_run: :workflow_run).where(workflow_runs: { board_task_id: task.id })
  }
end

# frozen_string_literal: true

# `waiting_input` left StepRun's states. No code ever set it, so no row is
# expected to hold it; one written by hand would no longer read or save.
class MoveWaitingInputStepRunsToRunning < ActiveRecord::Migration[8.1]
  def up
    moved = exec_update("UPDATE step_runs SET state = 'running' WHERE state = 'waiting_input'")
    say "moved #{moved} step runs from waiting_input to running"
  end

  def down; end
end

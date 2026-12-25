# frozen_string_literal: true

module BetweenQueries
  # Runs `action` once, right after the first SELECT of step runs inside the block.
  def after_loading_step_runs(action, &block)
    fired = false
    hook = lambda do |*, payload|
      next if fired || payload[:sql] !~ /\ASELECT "step_runs"/

      fired = true
      action.call
    end
    result = ActiveSupport::Notifications.subscribed(hook, "sql.active_record", &block)
    assert fired, "no step run was loaded"
    result
  end
end

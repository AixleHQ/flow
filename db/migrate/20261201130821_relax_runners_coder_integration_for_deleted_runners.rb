# frozen_string_literal: true

# A Coder integration can be removed once the runners that used it are deleted and
# their environments are gone (docs/design/agent-runtimes/runner-coder.md §12). The
# removal clears `integration_id` on the deleted runners, so the check requires an
# integration only on a `coder` runner that is not deleted. A deleted runner row is
# kept for the history of its sessions.
class RelaxRunnersCoderIntegrationForDeletedRunners < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :runners, name: "runners_coder_integration"
    add_check_constraint :runners,
                         "(runner_type = 'coder' AND (integration_id IS NOT NULL OR deleted_at IS NOT NULL)) " \
                         "OR (runner_type <> 'coder' AND integration_id IS NULL)",
                         name: "runners_coder_integration"
  end

  def down
    remove_check_constraint :runners, name: "runners_coder_integration"
    add_check_constraint :runners, "(runner_type = 'coder') = (integration_id IS NOT NULL)", name: "runners_coder_integration"
  end
end

# frozen_string_literal: true

# Every project has pages now, so the project's switch goes. A page of a project that had
# it off was not served, so it is disabled here rather than coming back at its old link:
# its members turn it on again in its settings. Setup checklist items that asked to turn
# pages on have nothing left to do.
#
# Dropped without an `ignored_columns` release first, by choice: a pod still on the
# previous release reads the column on every project screen, so those fail between
# DB Migrate and the end of the rollout.
class RetireProjectPagesSwitch < ActiveRecord::Migration[8.1]
  def up
    pages = execute(<<~SQL.squish)
      UPDATE pages
      SET state = 'off', updated_at = NOW()
      FROM projects
      WHERE projects.id = pages.project_id
        AND NOT projects.interactive_pages_enabled
        AND pages.state <> 'off'
    SQL
    items = execute("DELETE FROM template_setup_items WHERE kind = 'pages'")

    say "Disabled #{pages.cmd_tuples} pages and removed #{items.cmd_tuples} setup items"

    remove_column :projects, :interactive_pages_enabled
  end

  # Which projects had pages on is not kept.
  def down
    add_column :projects, :interactive_pages_enabled, :boolean, null: false, default: false
  end
end

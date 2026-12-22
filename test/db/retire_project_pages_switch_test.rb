# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261222154825_retire_project_pages_switch")

class RetireProjectPagesSwitchTest < ActiveSupport::TestCase
  # The schema is past this migration, so the column comes back for the test and is
  # dropped again by the migration itself; the test's transaction covers both.
  setup { migrate(:down) }
  teardown { Project.reset_column_information }

  def migrate(direction)
    migration = RetireProjectPagesSwitch.new
    migration.suppress_messages { migration.public_send(direction) }
    Project.reset_column_information
  end

  def project_with_switch(value)
    create(:project, :standalone).tap { |project| project.update_columns(interactive_pages_enabled: value) }
  end

  test "a page the switch kept from being served is disabled, and one that was served is left alone" do
    hidden = create(:page, :published, project: project_with_switch(false))
    paused = create(:page, :published, :paused, project: hidden.project)
    served = create(:page, :published, project: project_with_switch(true))

    migrate(:up)

    assert_equal %w[off off enabled], [ hidden, paused, served ].map { |page| page.reload.state }
    assert_not Project.column_names.include?("interactive_pages_enabled")
  end

  test "checklist items that asked to turn pages on are removed, the others stay" do
    project = project_with_switch(false)
    install = project.template_installs.create!(
      installed_by: project.owner, namespace: "acme", slug: "x", version: 1, commit_sha: "b" * 40,
      package_digest: "d", idempotency_key: "k"
    )
    secret = install.setup_items.create!(kind: "secret", ref: "secret:X", detail: { "name" => "X" })
    install.setup_items.create!(kind: "board", ref: "pages").update_columns(kind: "pages")

    migrate(:up)

    assert_equal [ secret ], install.setup_items.reload.to_a
  end
end

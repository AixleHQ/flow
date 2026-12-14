# frozen_string_literal: true

require "test_helper"

class Templates::MoveWorkflowCatalogJobTest < ActiveJob::TestCase
  setup do
    @company = create(:company)
    @publisher = create(:user, company: @company, name: "Dana")
    @admin = create(:user, :admin, company: @company, name: "Ari")
    @project = create(:project, company: @company, owner: @publisher, name: "People ops")
    @published_at = Time.zone.parse("2026-10-19 08:00")
  end

  def share(project, name, publisher: @publisher)
    workflow = create(:workflow, scope: project, name: name, description: "Sums up the tasks of the week.",
                                 published_at: @published_at, published_by: publisher)
    create(:step, workflow: workflow, name: "Fetch")
    workflow
  end

  def move = perform_enqueued_jobs(only: Notifications::FanOutJob) { Templates::MoveWorkflowCatalogJob.perform_now }

  test "each shared workflow becomes a company template once, under its publisher and date" do
    workflow = share(@project, "Weekly digest")

    assert_equal [ :moved ], move.map(&:status)
    assert_equal [ :skipped ], move.map(&:status)

    template = CatalogTemplate.of_company(@company).sole
    assert_equal [ "Weekly digest", "workflow", 1, "Sums up the tasks of the week." ],
                 [ template.name, template.kind, template.version, template.summary ]
    assert_equal [ @publisher, @project, [ workflow.id ], @published_at ],
                 [ template.published_by, template.source_project, template.source_selection["workflow_ids"], template.created_at ]
  end

  test "a name two projects shared is told apart by the project's name" do
    share(@project, "Weekly digest")
    share(create(:project, company: @company, owner: @publisher, name: "Finance"), "Weekly digest")

    move

    assert_equal [ "Weekly digest", "Weekly digest (Finance)" ], CatalogTemplate.of_company(@company).order(:id).pluck(:name)
  end

  test "a workflow the export refuses stays where it is, and its publisher hears why" do
    workflow = share(@project, "Ping Sentry")
    server = create(:mcp_server, name: "Sentry", scope: @project, headers: { "Authorization" => "Bearer sk-live-123" })
    workflow.steps.sole.update!(mcp_server_ids: [ server.id ])

    assert_equal [ :refused ], move.map(&:status)

    assert_empty CatalogTemplate.of_company(@company)
    item = Notification.find_by!(user: @publisher, kind: "company_template.not_moved")
    assert_match(/Authorization holds a literal value/, item.params["reasons"].join)
    assert_not Notification.exists?(user: @admin)
  end

  test "a publisher who has left: the company's admins hear it instead" do
    workflow = share(@project, "Ping Sentry")
    server = create(:mcp_server, name: "Sentry", scope: @project, headers: { "Authorization" => "Bearer sk-live-123" })
    workflow.steps.sole.update!(mcp_server_ids: [ server.id ])
    @publisher.company_memberships.find_by!(company: @company).update_column(:state, "revoked")

    move

    assert Notification.exists?(user: @admin, kind: "company_template.not_moved")
    assert_not Notification.exists?(user: @publisher)
  end

  test "a workflow of a project the whole company cannot open is not moved" do
    share(@project, "Salaries")
    @project.update!(visibility: "private")

    assert_equal [ :refused ], move.map(&:status)

    assert_empty CatalogTemplate.of_company(@company)
    item = Notification.find_by!(user: @publisher, kind: "company_template.not_moved")
    assert_match(/not open to the whole company/, item.params["reasons"].join)
  end
end

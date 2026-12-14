# frozen_string_literal: true

require "test_helper"

class Templates::PublisherTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    create(:tool, :system, name: "board_add_comment")
    template = create_catalog_template
    @project = Templates::Installer.new(catalog_template: template, user: @user, target: { company: @company },
                                        idempotency_key: SecureRandom.hex(4)).apply.project
    @workflow = @project.workflows.find_by!(name: "Delivery")
  end

  def publisher(project: @project, user: @user, name: "Delivery", selection: { workflow_ids: [ @workflow.id ] }, **options)
    Templates::Publisher.new(owner: @company, project: project, user: user, name: name, selection: selection, **options)
  end

  def publish(**options)
    publisher = publisher(**options)
    publisher.publish!(confirm: publisher.preview.digest)
  end

  test "a preview publishes nothing; its digest publishes into the company's own catalog" do
    preview = assert_no_difference(-> { CatalogTemplate.count }) { publisher.preview }

    assert preview.ok?
    assert_equal "Everyone in #{@company.name} will see this template and can install it, with the files listed.",
                 preview.audience
    assert_not(preview.notes.any? { |note| note.include?("README.md") }, "the README note is for the public catalog")

    template = publisher.publish!(confirm: preview.digest)

    assert_equal [ CatalogTemplate.company_namespace(@company), "delivery", 1, "workflow" ],
                 [ template.namespace, template.slug, template.version, template.kind ]
    assert_equal [ @company, @user, @project, [ @workflow.id ] ],
                 [ template.company, template.published_by, template.source_project, template.source_selection["workflow_ids"] ]
    assert_includes CatalogTemplate.visible_to(@user), template
    assert_not_includes CatalogTemplate.visible_to(create(:user, :employee)), template
    assert_not_includes CatalogTemplate.listed, template
  end

  test "a package that changed since its preview is refused" do
    error = assert_raises(Templates::Publisher::Error) { publisher.publish!(confirm: "0" * 64) }

    assert_match(/changed since its preview/, error.message)
    assert_equal 0, CatalogTemplate.where(company: @company).count
  end

  test "the same resources again are a new version; another project cannot take the name" do
    first = publish
    second = publish

    assert_equal [ first.id, 2 ], [ second.id, second.version ]
    other = create(:project, company: @company, owner: @user)
    error = assert_raises(Templates::Publisher::Error) do
      publish(project: other, selection: { workflow_ids: [ create(:workflow, scope: other, name: "Delivery").id ] })
    end
    assert_match(/already exists in this catalog/, error.message)
  end

  test "a new version comes from the template's own project, with its workflows still there" do
    template = publish
    other = create(:project, company: @company, owner: @user)

    moved = assert_raises(Templates::Publisher::NotAllowed) { publisher(project: other, template: template).preview }
    assert_match(/from the template's own source/, moved.message)

    ColumnWorkflowBinding.where(workflow: @workflow).delete_all
    Versions.archive!(@workflow, actor: Versions::Actor.ui(@user))
    archived = assert_raises(Templates::Publisher::NotAllowed) { publisher(selection: {}, template: template).preview }
    assert_match(/archived or deleted/, archived.message)
  end

  test "a viewer cannot publish, nor can a company publish another company's project" do
    viewer = create(:user, :viewer, company: @company)
    @project.add_collaborator(viewer)
    assert_raises(Templates::Publisher::NotAllowed) { publisher(user: viewer).preview }

    stranger = create(:company)
    error = assert_raises(Templates::Publisher::NotAllowed) do
      Templates::Publisher.new(owner: stranger, project: @project, user: @user, name: "Delivery",
                               selection: { workflow_ids: [ @workflow.id ] }).preview
    end
    assert_match(/is not a project of/, error.message)
  end

  test "a company's template installs into the company's projects and nowhere else" do
    template = publish(name: "Dev team", selection: { whole_project: true })

    installed = Templates::Installer.new(catalog_template: template, user: @user, target: { company: @company },
                                         idempotency_key: SecureRandom.hex(4)).apply
    assert_equal [ "project", [ "Delivery" ] ], [ template.kind, installed.project.workflows.pluck(:name) ]

    elsewhere = create(:user, :admin, :onboarding_completed)
    error = assert_raises(Templates::Planner::NotAllowed) do
      Templates::Planner.new(catalog_template: template, user: elsewhere, target: { company: elsewhere.companies.first }).call
    end
    assert_match(/belongs to another company/, error.message)
  end
end

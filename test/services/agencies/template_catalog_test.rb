# frozen_string_literal: true

require "test_helper"

class Agencies::TemplateCatalogTest < ActiveSupport::TestCase
  setup do
    @agency = create(:agency)
    @client = create(:company, :trialing)
    AgencyAttachment.start!(agency: @agency, company: @client, source: "operator")
    @admin = create(:agency_membership, :admin, :all_clients, agency: @agency).user
    create(:tool, :system, name: "board_add_comment")
    @template = create_catalog_template.tap { |template| template.update!(agency_id: @agency.id) }
  end

  def install
    Agencies::TemplateCatalog.install!(agency: @agency, user: @admin, template_id: @template.id,
                                       company_ids: [ @client.id ]).sole
  end

  test "installing a newer version in a client that has the template updates its project; the same one is refused" do
    first = install
    assert_equal "installed", first.message

    assert_equal [ false, "already has version 3" ], [ install.ok, install.message ]

    package = @template.to_package
    package.definition["version"] = 4
    @template.assign_package(package, commit_sha: SecureRandom.hex(20)).save!
    second = install

    assert_equal [ true, "updated", first.project_id ], [ second.ok, second.message, second.project_id ]
    assert_equal 1, @client.projects.count
    assert_equal({ @client.id => 4 }, Agencies::TemplateCatalog.installed_versions(@template, [ @client.id ]))
  end

  test "a project the agency publishes goes into its own namespace and installs in another client" do
    project = create(:project, company: @client, owner: @admin)
    agent = create(:agent, scope: project, name: "support_agent")
    create(:step, workflow: create(:workflow, scope: project, name: "Triage"), name: "Answer", agent: agent)
    other = create(:company, :trialing)
    AgencyAttachment.start!(agency: @agency, company: other, source: "operator")

    published = Agencies::TemplateCatalog.publish!(agency: @agency, project: project, name: "Support_desk v2")
    outcome = Agencies::TemplateCatalog.install!(agency: @agency, user: @admin, template_id: published.id,
                                                 company_ids: [ other.id ]).sole

    assert_equal [ CatalogTemplate.agency_namespace(@agency), "support-desk-v2", 1 ],
                 [ published.namespace, published.slug, published.version ]
    assert outcome.ok, outcome.message
    assert_equal [ "support_agent" ], Project.find(outcome.project_id).agents.pluck(:name)
  end

  test "a project whose step uses one of its own files is refused, saying why, and nothing is published" do
    project = create(:project, company: @client, owner: @admin)
    asset = create(:asset, scope: project, name: "pricing.md")
    create(:step, workflow: create(:workflow, scope: project, name: "Quote"), name: "Price", asset_ids: [ asset.id ])

    error = assert_raises(Templates::Exporter::ExportError) do
      Agencies::TemplateCatalog.publish!(agency: @agency, project: project, name: "Quotes")
    end

    assert_match(/uses the project's file pricing\.md/, error.message)
    assert_match(/carries no project files/, error.message)
    assert_no_match(/include_assets/, error.message)
    assert_not CatalogTemplate.exists?(agency_id: @agency.id, slug: "quotes")
  end
end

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

  def upload(asset, text, version)
    create(:asset_version, asset: asset, version: version, file: AssetFileUploader.upload(StringIO.new(text), :store))
  end

  def publish(project, name)
    publisher = Templates::Publisher.new(owner: @agency, project: project, user: @admin, name: name,
                                         selection: { whole_project: true })
    publisher.publish!(confirm: publisher.preview.digest)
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

    published = publish(project, "Support_desk v2")
    outcome = Agencies::TemplateCatalog.install!(agency: @agency, user: @admin, template_id: published.id,
                                                 company_ids: [ other.id ]).sole

    assert_equal [ CatalogTemplate.agency_namespace(@agency), "support-desk-v2", 1 ],
                 [ published.namespace, published.slug, published.version ]
    assert outcome.ok, outcome.message
    assert_equal [ "support_agent" ], Project.find(outcome.project_id).agents.pluck(:name)
  end

  test "a project's files go with it, and an update leaves the client's last version one revert away" do
    project = create(:project, company: @client, owner: @admin)
    agent = create(:agent, scope: project, name: "quoter", persona: "Quotes in euros.")
    asset = create(:asset, scope: project, name: "pricing.md")
    upload(asset, "v1 prices", 1)
    create(:step, workflow: create(:workflow, scope: project, name: "Quote"), name: "Price", agent: agent,
                  asset_ids: [ asset.id ])
    other = create(:company, :trialing)
    AgencyAttachment.start!(agency: @agency, company: other, source: "operator")

    first = publish(project, "Quotes")
    installed = Project.find(Agencies::TemplateCatalog.install!(agency: @agency, user: @admin, template_id: first.id,
                                                                company_ids: [ other.id ]).sole.project_id)
    copy = installed.assets.find_by!(name: "pricing.md")
    assert_equal "v1 prices", copy.versions.order(:version).last.file.read

    Versions.save!(agent, actor: Versions::Actor.ui(@admin)) { agent.update!(persona: "Quotes in dollars.") }
    upload(asset, "v2 prices", 2)
    second = publish(project, "Quotes")
    assert Agencies::TemplateCatalog.install!(agency: @agency, user: @admin, template_id: second.id,
                                              company_ids: [ other.id ]).sole.ok

    client_agent = installed.agents.find_by!(name: "quoter")
    assert_equal "Quotes in dollars.", client_agent.persona
    assert_equal [ "v2 prices", "v1 prices" ], copy.versions.order(version: :desc).map { |version| version.file.read }

    Versions.revert!(client_agent, to: client_agent.entity_versions.last, actor: Versions::Actor.ui(@admin))
    assert_equal "Quotes in euros.", client_agent.reload.persona
  end
end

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
end

# frozen_string_literal: true

require "test_helper"

class CatalogTemplateTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @publisher = create(:user, company: @company)
    @project_owner = create(:user, company: @company)
    @template = create_catalog_template.tap do |row|
      row.update!(company: @company, namespace: CatalogTemplate.company_namespace(@company), published_by: @publisher,
                  source_project: create(:project, company: @company, owner: @project_owner))
    end
  end

  test "a template belongs to an agency or a company, never both" do
    @template.agency = create(:agency)

    assert_not @template.valid?
    assert_includes @template.errors[:base], "A template belongs to an agency or a company, not both"
  end

  test "a company's template is seen by the company's members, and never listed publicly" do
    assert_includes CatalogTemplate.visible_to(create(:user, company: @company)), @template
    assert_not_includes CatalogTemplate.visible_to(create(:user, :with_company)), @template
    assert_not_includes CatalogTemplate.visible_to(nil), @template
    assert_not_includes CatalogTemplate.listed, @template
    assert_nil CatalogTemplate.find_by_identifier(@template.identifier)
    assert_equal @template, CatalogTemplate.find_for(@template.identifier, @publisher)
  end

  test "its publisher, the owner of its project and an admin withdraw it; a colleague or a viewer does not" do
    allowed = [ @publisher, @project_owner, create(:user, :admin, company: @company) ]
    refused = [ create(:user, :employee, company: @company), create(:user, :viewer, company: @company), nil ]

    assert_equal [ true, true, true ], allowed.map { |user| @template.withdrawable_by?(user) }
    assert_equal [ false, false, false ], refused.map { |user| @template.withdrawable_by?(user) }
  end
end

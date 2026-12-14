# frozen_string_literal: true

# docs/design/company-templates.md §3: a company's own template catalog beside the
# public one and the agencies'.
class AddCompanyOwnershipToCatalogTemplates < ActiveRecord::Migration[8.1]
  def change
    add_reference :catalog_templates, :company, foreign_key: { on_delete: :cascade }
    add_reference :catalog_templates, :published_by, foreign_key: { to_table: :users, on_delete: :nullify }
    add_reference :catalog_templates, :source_project, foreign_key: { to_table: :projects, on_delete: :nullify }
    add_column :catalog_templates, :source_selection, :jsonb, null: false, default: {}
    add_check_constraint :catalog_templates, "agency_id IS NULL OR company_id IS NULL", name: "catalog_templates_one_owner"
  end
end

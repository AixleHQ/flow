# frozen_string_literal: true

# An agency's own template catalog (docs/design/agency-partners.md §6.5): rows only
# its staff see and install, kept out of the public catalog and its sync.
class AddAgencyToCatalogTemplates < ActiveRecord::Migration[8.1]
  def change
    add_reference :catalog_templates, :agency, foreign_key: { on_delete: :cascade }
  end
end

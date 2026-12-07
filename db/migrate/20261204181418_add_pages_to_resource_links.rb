# frozen_string_literal: true

class AddPagesToResourceLinks < ActiveRecord::Migration[8.1]
  RESOURCES = %w[tool_id skill_id mcp_server_id asset_id repository_id config_item_id aws_oidc_role_id integration_id
                 project_tracker_id google_role_id azure_role_id].freeze

  def up
    %i[step workflow].each do |owner|
      table = :"#{owner}_resource_links"
      add_reference table, :page, foreign_key: { on_delete: :cascade }, index: { where: "page_id IS NOT NULL" }
      add_column table, :page_access, :string
      add_index table, [ :"#{owner}_id", :page_id ], unique: true, where: "page_id IS NOT NULL",
                                                      name: "index_#{table}_on_#{owner}_id_and_page_id"
      remove_check_constraint table, name: "#{table}_one_resource"
      add_check_constraint table, "num_nonnulls(#{(RESOURCES + %w[page_id]).join(', ')}) = 1", name: "#{table}_one_resource"
    end
  end

  def down
    %i[step workflow].each do |owner|
      table = :"#{owner}_resource_links"
      execute "DELETE FROM #{table} WHERE page_id IS NOT NULL"
      remove_check_constraint table, name: "#{table}_one_resource"
      add_check_constraint table, "num_nonnulls(#{RESOURCES.join(', ')}) = 1", name: "#{table}_one_resource"
      remove_column table, :page_access
      remove_reference table, :page
    end
  end
end

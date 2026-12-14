# frozen_string_literal: true

class AddVisibilityToProjects < ActiveRecord::Migration[8.1]
  def change
    add_column :projects, :visibility, :string, null: false, default: "company_admins"
  end
end

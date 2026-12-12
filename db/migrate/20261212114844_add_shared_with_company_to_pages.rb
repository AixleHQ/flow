# frozen_string_literal: true

class AddSharedWithCompanyToPages < ActiveRecord::Migration[8.1]
  def change
    add_column :pages, :shared_with_company, :boolean, default: false, null: false
  end
end

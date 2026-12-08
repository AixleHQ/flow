# frozen_string_literal: true

class RemoveInteractivePagesEnabledFromCompanies < ActiveRecord::Migration[8.1]
  def change
    remove_column :companies, :interactive_pages_enabled, :boolean, null: false, default: false
  end
end

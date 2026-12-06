# frozen_string_literal: true

class AddInteractivePagesSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :companies, :interactive_pages_enabled, :boolean, null: false, default: false
    add_column :projects, :interactive_pages_enabled, :boolean, null: false, default: false
  end
end

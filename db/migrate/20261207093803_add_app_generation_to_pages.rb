# frozen_string_literal: true

class AddAppGenerationToPages < ActiveRecord::Migration[8.1]
  def change
    add_column :pages, :app_generation, :integer, null: false, default: 0
  end
end

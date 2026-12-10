# frozen_string_literal: true

class AddAnalyticsModeToCompanies < ActiveRecord::Migration[8.1]
  def change
    add_column :companies, :analytics_mode, :string, null: false, default: "on"
  end
end

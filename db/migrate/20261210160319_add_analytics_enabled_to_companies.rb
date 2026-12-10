# frozen_string_literal: true

class AddAnalyticsEnabledToCompanies < ActiveRecord::Migration[8.1]
  def change
    add_column :companies, :analytics_enabled, :boolean, null: false, default: true
  end
end

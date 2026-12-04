# frozen_string_literal: true

class AddDeliveryReportToEmailMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :email_messages, :delivery_report, :jsonb, default: {}, null: false
  end
end

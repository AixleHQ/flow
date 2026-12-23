# frozen_string_literal: true

class AddThreadsToPageMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :page_messages, :notes, :jsonb, null: false, default: []
    add_column :page_messages, :reply_to_n, :integer
  end
end

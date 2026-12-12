# frozen_string_literal: true

class CreateReleaseAnnouncements < ActiveRecord::Migration[8.1]
  def change
    create_table :release_announcements do |t|
      t.string :version, null: false
      t.string :versions, array: true, null: false, default: []
      t.integer :notified_count, null: false, default: 0
      t.timestamps
    end
    add_index :release_announcements, :version, unique: true

    change_column_null :notifications, :company_id, true
  end
end

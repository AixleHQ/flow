# frozen_string_literal: true

class AddSessionViewToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :session_view, :string
  end
end

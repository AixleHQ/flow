# frozen_string_literal: true

class AddPasswordAccessToPages < ActiveRecord::Migration[8.1]
  def change
    add_column :pages, :password_access, :boolean, default: true, null: false
  end
end

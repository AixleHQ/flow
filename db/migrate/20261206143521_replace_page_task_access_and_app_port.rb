# frozen_string_literal: true

class ReplacePageTaskAccessAndAppPort < ActiveRecord::Migration[8.1]
  def change
    remove_column :pages, :task_access, :string, null: false, default: "none"
    remove_column :pages, :app_port, :integer
    add_column :pages, :app_open, :boolean, null: false, default: false
  end
end

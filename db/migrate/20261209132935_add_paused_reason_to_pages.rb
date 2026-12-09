# frozen_string_literal: true

class AddPausedReasonToPages < ActiveRecord::Migration[8.1]
  def change
    add_column :pages, :paused_reason, :string
  end
end

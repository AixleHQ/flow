# frozen_string_literal: true

class AllowPagesWithoutExpiry < ActiveRecord::Migration[8.1]
  def change
    change_column_null :pages, :expires_at, true
  end
end

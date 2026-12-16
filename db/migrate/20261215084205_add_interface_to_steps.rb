# frozen_string_literal: true

class AddInterfaceToSteps < ActiveRecord::Migration[8.1]
  def change
    add_column :steps, :interface, :string
  end
end

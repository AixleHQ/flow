# frozen_string_literal: true

# The company whose record an operator action touched, for filtering the trail by
# company. No foreign key, like operator_id: the trail outlives the company.
class AddCompanyToOperatorActions < ActiveRecord::Migration[8.1]
  def change
    add_column :operator_actions, :company_id, :bigint
    add_index :operator_actions, [ :company_id, :created_at ]
  end
end

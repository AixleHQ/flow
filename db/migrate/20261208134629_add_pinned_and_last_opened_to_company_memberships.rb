# frozen_string_literal: true

class AddPinnedAndLastOpenedToCompanyMemberships < ActiveRecord::Migration[8.1]
  def change
    add_column :company_memberships, :pinned_at, :datetime
    add_column :company_memberships, :last_opened_at, :datetime
  end
end

# frozen_string_literal: true

class AddClosedByNameToPageReviews < ActiveRecord::Migration[8.1]
  def change
    add_column :page_reviews, :closed_by_name, :string
  end
end

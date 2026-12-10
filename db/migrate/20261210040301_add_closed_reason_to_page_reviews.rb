# frozen_string_literal: true

class AddClosedReasonToPageReviews < ActiveRecord::Migration[8.1]
  def change
    add_column :page_reviews, :closed_reason, :string
  end
end

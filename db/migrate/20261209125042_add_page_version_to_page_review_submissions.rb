# frozen_string_literal: true

class AddPageVersionToPageReviewSubmissions < ActiveRecord::Migration[8.1]
  def change
    add_column :page_review_submissions, :page_version, :integer
  end
end

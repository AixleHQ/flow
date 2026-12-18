# frozen_string_literal: true

# A saved view of the project's tasks: the Tasks list and every board's Presets
# menu list the same views (docs/design/multi-boards.md, saved views).
class BoardViewPreset < ApplicationRecord
  belongs_to :project
  belongs_to :user

  validates :name, presence: true
  validates :name, uniqueness: { scope: %i[project_id user_id] }
  validates :filters, presence: true

  scope :personal, ->(user) { where(user: user) }
  scope :shared_presets, -> { where(shared: true) }
  scope :visible_to, ->(user) { personal(user).or(shared_presets) }
end

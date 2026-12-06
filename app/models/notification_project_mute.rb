# frozen_string_literal: true

# A project whose notifications a person does not want, except the kinds that pass a mute.
class NotificationProjectMute < ApplicationRecord
  belongs_to :user
  belongs_to :project

  validates :project_id, uniqueness: { scope: :user_id }
end

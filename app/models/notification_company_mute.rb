# frozen_string_literal: true

# A person who turned off the Inbox for one workspace: nothing from it reaches
# them unless the kind passes mutes.
class NotificationCompanyMute < ApplicationRecord
  belongs_to :user
  belongs_to :company

  validates :company_id, uniqueness: { scope: :user_id }
end

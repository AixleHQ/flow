# frozen_string_literal: true

# A person's switch for one notification kind, kept only while it differs from the kind's default.
class NotificationPreference < ApplicationRecord
  belongs_to :user

  validates :kind, presence: true, uniqueness: { scope: :user_id },
                   inclusion: { in: ->(_) { Notifications::Registry.keys } }
  validates :enabled, inclusion: { in: [ true, false ] }
end

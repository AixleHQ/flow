# frozen_string_literal: true

# A workspace the agency runs for its own work. Never attached to it: nothing it
# pays for earns the agency a share. Recorded by an operator.
class AgencyOwnWorkspace < ApplicationRecord
  belongs_to :agency
  belongs_to :company

  validates :company_id, uniqueness: { message: "is already recorded as an agency's own workspace" }
  validate :not_a_client

  private

  def not_a_client
    return unless company && AgencyAttachment.live.exists?(company_id: company.id)

    errors.add(:company, "is attached to an agency as a client")
  end
end

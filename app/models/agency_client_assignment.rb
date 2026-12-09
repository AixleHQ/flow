# frozen_string_literal: true

# One client an agency admin gave to one person of their staff.
class AgencyClientAssignment < ApplicationRecord
  belongs_to :agency_membership
  belongs_to :company

  validates :company_id, uniqueness: { scope: :agency_membership_id }
end

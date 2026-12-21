# frozen_string_literal: true

class SessionAdmissionPool < ApplicationRecord
  # The cap of a project with no limit at all. The column is NOT NULL and
  # positive, so no limit is the largest value an integer column holds.
  UNBOUNDED_LIMIT = 2_147_483_647

  has_many :session_admissions
end

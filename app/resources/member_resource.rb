# frozen_string_literal: true

# A members-page row serialized from a CompanyMembership: global identity
# fields come from the user, per-company role/state/invitation data from the
# membership itself. `id` is the USER id — member routes are keyed by user_id.
class MemberResource < ApplicationResource
  # No `Member` model exists — resolve DB column types (invited_at/accepted_at)
  # and the role/state/position values from CompanyMembership so Typelizer
  # doesn't emit `unknown` or a bare `string`.
  typelize_from CompanyMembership

  attributes :invited_at, :accepted_at

  typelize :boolean
  attribute :invitation_expired, &:invitation_expired?

  typelize :number
  attribute :id, &:user_id

  typelize :string
  attribute :email do |membership|
    membership.user.email
  end

  typelize :string
  attribute :name do |membership|
    membership.user.name
  end

  attribute :role do |membership|
    membership.role.to_s
  end

  attribute :state do |membership|
    membership.state.to_s
  end

  attribute :position do |membership|
    # Per company: the same person can hold a different position in each.
    membership.position&.to_s
  end

  typelize :string
  attribute :created_at do |membership|
    membership.user.created_at
  end

  typelize "number | null"
  attribute :agency_id, &:agency_id

  typelize "string | null"
  attribute :agency_name do |membership|
    membership.agency&.name
  end

  typelize "{ id: number; name: string } | null"
  attribute :invited_by do |membership|
    next nil if membership.invited_by.blank?

    { id: membership.invited_by.id, name: membership.invited_by.name }
  end
end

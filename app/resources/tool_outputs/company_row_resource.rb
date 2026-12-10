# frozen_string_literal: true

module ToolOutputs
  # One row of list_companies: a company the caller belongs to, rendered from their membership in it.
  class CompanyRowResource < BaseResource
    typelize_from CompanyMembership

    typelize :number
    attribute(:id, &:company_id)

    typelize :string
    attribute(:name) { |membership| membership.company.name }

    typelize :string
    attribute(:slug) { |membership| membership.company.slug }

    attribute(:role) { |membership| membership.role.to_s }
  end
end

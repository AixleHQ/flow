# frozen_string_literal: true

module Api
  module Client
    module V1
      # A company the sign-in reaches, read from the person's membership in it.
      class CompanyResource < Api::Client::ApplicationResource
        attribute(:id, &:company_id)

        attribute :slug do |membership|
          membership.company.slug
        end

        attribute :name do |membership|
          membership.company.name
        end

        attribute :role do |membership|
          membership.role.to_s
        end
      end
    end
  end
end

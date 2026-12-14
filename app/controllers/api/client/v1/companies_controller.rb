# frozen_string_literal: true

module Api
  module Client
    module V1
      class CompaniesController < Api::Client::ApplicationController
        # @summary The companies this sign-in reaches, and the ones it leaves out
        # @auth [client_bearer]
        # @response Companies(200) [Hash{ data: Array<Hash{ id: Integer, slug: String, name: String, role: String }>, meta: Hash{ unreachable: Array<Hash{ id: Integer, slug: String, name: String, reason: String }> } }]
        # @response No company reached(403) [Hash{ error: String, message: String, unreachable: Array<Hash{ id: Integer, slug: String, name: String, reason: String }> }]
        def index
          memberships = current_user.company_memberships.active.where(company_id: reach_company_ids)
                                    .includes(:company).sort_by { |m| m.company.name }

          render json: {
            data: memberships.map { |m| { id: m.company.id, slug: m.company.slug, name: m.company.name, role: m.role.to_s } },
            meta: { unreachable: unreachable_companies }
          }
        end
      end
    end
  end
end

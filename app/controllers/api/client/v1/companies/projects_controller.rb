# frozen_string_literal: true

module Api
  module Client
    module V1
      module Companies
        class ProjectsController < Api::Client::ApplicationController
          # @summary The projects the person can open in one company, archived ones left out
          # @auth [client_bearer]
          # @parameter company_id(path) [!Integer] The company's id, from GET /companies
          # @response Projects(200) [Hash{ data: Array<Hash{ id: Integer, slug: String, name: String, state: String, url: String }> }]
          def index
            company = Company.where(id: reach_company_ids).find(params[:company_id])
            projects = Project.for_user(current_user).where(company: company).where.not(state: "archived")
                              .includes(:company).order(:name)

            render json: ProjectResource.new(projects).serialize
          end
        end
      end
    end
  end
end

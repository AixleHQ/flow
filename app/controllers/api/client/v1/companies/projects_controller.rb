# frozen_string_literal: true

module Api
  module Client
    module V1
      module Companies
        class ProjectsController < Api::Client::ApplicationController
          # @summary The projects the person can open in one company, archived ones left out
          # @auth [client_bearer]
          # @parameter company_slug(path) [!String] The company's slug, from GET /companies
          # @response Projects(200) [Hash{ data: Array<Hash{ id: Integer, slug: String, name: String, state: String, url: String }> }]
          def index
            company = Company.where(id: reach_company_ids).find_by!(slug: params[:company_slug])
            projects = Project.for_user(current_user).where(company: company).where.not(state: "archived").order(:name)

            render json: { data: projects.map { |project| project_row(company, project) } }
          end

          private

          def project_row(company, project)
            { id: project.id, slug: project.slug, name: project.name, state: project.state.to_s,
              url: absolute_url(company_project_path(company.slug, project.id)) }
          end
        end
      end
    end
  end
end

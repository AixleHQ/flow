# frozen_string_literal: true

module Api
  module Client
    module V1
      class ProjectResource < Api::Client::ApplicationResource
        attributes :id, :slug, :name

        attribute :state do |project|
          project.state.to_s
        end

        attribute :url do |project|
          absolute_url(company_project_path(project.company.slug, project.id))
        end
      end
    end
  end
end

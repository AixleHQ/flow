# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        # The runs of one workflow, for the builder's Runs tab: the same rows as the
        # project's Sessions & Runs list. Archived workflows and drafts have runs too.
        class RunsController < Workflows::ApplicationController
          include SessionListQuery

          def index
            workflow = current_project.workflows.find(params[:workflow_id])
            feed = SessionsRunsFeed.new(
              project: current_project,
              viewer: current_user,
              type: "run",
              filters: { workflow_id: workflow.id, status: params[:status].presence }.compact,
              query: list_query
            )
            result = feed.page(page: [ params[:page].to_i, 1 ].max, limit: per_page)

            render json: {
              entries: result.entries.map { |entry| RunListEntryResource.new(entry.record).to_h },
              total: result.pagy.count,
              next_page: result.pagy.next
            }
          end
        end
      end
    end
  end
end

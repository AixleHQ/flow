# frozen_string_literal: true

module PersonalTools
  # Every review of a project with its feedback (docs/design/interactive-pages.md §6.9).
  class ListProjectReviews < Base
    tool do
      display_name "List Project Reviews"
      description "List a project's page reviews, newest first, open and completed, each with its feedback as " \
                  "Markdown (notes grouped by label, with where on the page each points)."
      audience :user
      tags :reviews
      read_only
      returns reviews: [ "ToolOutputs::PageReviewWithFeedbackResource" ]
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
      param :state, type: :string, enum: %w[open completed], description: "Only open or only completed reviews."
      param :limit, type: :integer, description: "At most this many reviews (default 20, cap 50)."
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::ReviewsPolicy, project: project)
      reviews = PageReview.where(project: project).includes(:page, :submissions, :board_task, step_run: :step)
      reviews = reviews.where(state: params[:state]) if params[:state].present?
      limit = params[:limit].to_i.clamp(1, 50).then { |n| params[:limit].present? ? n : 20 }
      success(reviews: ToolOutputs::PageReviewWithFeedbackResource.new(reviews.order(created_at: :desc).limit(limit)).to_h)
    end
  end
end

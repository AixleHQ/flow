# frozen_string_literal: true

module PersonalTools
  # "What is waiting for my review?" (docs/design/interactive-pages.md §6.9): open reviews
  # in the person's projects that they have not reviewed yet.
  class ListMyReviews < Base
    tool do
      display_name "List My Reviews"
      description "List the open page reviews waiting for you: open reviews in every project you can reach in " \
                  "one company (or in one project) that you have not reviewed yet. Each has the page's address, " \
                  "what the reviewer was asked to look at, and the run, step and board task it belongs to. " \
                  "Review one with submit_review."
      audience :user
      tags :reviews
      read_only
      returns reviews: [ "ToolOutputs::PageReviewResource" ]
      param :project_id, type: :integer, description: "Only this project. Omit it to list every project in the company."
      param :company_id, type: :integer,
            description: "The company to list when project_id is omitted. Needed only when you belong to more than one."
    end

    def execute
      projects = if params[:project_id].present?
        project = find_project!
        authorize!(project, :index?, policy: Web::Company::Projects::ReviewsPolicy, project: project)
        accessible_projects.where(id: project.id)
      else
        accessible_projects.where(company_id: resolve_company!.id)
      end
      reviewed = PageReviewSubmission.where(user_id: user.id).select(:page_review_id)
      reviews = PageReview.where(project_id: projects.select(:id), state: "open").where.not(id: reviewed)
                          .includes(:page, :board_task, step_run: :step).order(:created_at).limit(100)
      success(reviews: ToolOutputs::PageReviewResource.new(reviews).to_h)
    end
  end
end

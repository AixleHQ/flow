# frozen_string_literal: true

# Addresses of Flow's own screens, for an agent to put in what it writes (a report, a review
# note, a comment) so a member opens the place in one click. They open for signed-in members
# only; a page's public address is Page#url.
module FlowLinks
  module_function

  def page(page)
    helpers.company_project_page_url(page.project, page, **options(page.project))
  end

  def review(review)
    helpers.company_project_review_url(review.project, review, **options(review.project))
  end

  def task(task)
    project = task.board.project
    helpers.company_project_task_url(project, task.number, **options(project))
  end

  def run(run)
    helpers.company_project_workflow_run_url(run.project, run, **options(run.project))
  end

  def options(project)
    { company_slug: project.company.slug, host: Settings.domain, protocol: Settings.protocol }
  end

  def helpers = Rails.application.routes.url_helpers
end

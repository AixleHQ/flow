# frozen_string_literal: true

# A link to one comment: its task's page, which opens on the Comments tab scrolled to the
# comment the anchor names (COMMENT_ANCHOR in TaskDetailSidebar.tsx reads it).
module TaskCommentLink
  module_function

  def anchor(comment_id) = "comment-#{comment_id}"

  def url(comment, task: comment.board_task)
    project = task.board.project
    Rails.application.routes.url_helpers.company_project_task_url(
      project, task.number, company_slug: project.company.slug, anchor: anchor(comment.id),
                            host: Settings.domain, protocol: Settings.protocol
    )
  end
end

# frozen_string_literal: true

module PersonalTools
  # One review as the review tools return it.
  module ReviewRow
    module_function

    def call(review, with_feedback: false)
      row = {
        review_id: review.id, project_id: review.project_id, page_id: review.page.public_id,
        page_title: review.page.title, url: review.page.url, state: review.state.to_s,
        mode: review.mode.to_s, verdict: review.verdict&.to_s, note: review.note, version: review.page_version,
        latest_version: review.page.latest_version,
        step: review.step_run&.step&.name, run_id: review.workflow_run_id, task_number: review.board_task&.number,
        opened_at: review.created_at.iso8601
      }.compact
      row[:feedback] = Pages::Feedback.review(review) if with_feedback
      row
    end
  end
end

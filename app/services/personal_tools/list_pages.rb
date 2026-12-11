# frozen_string_literal: true

module PersonalTools
  # A project's pages (docs/design/interactive-pages.md §6.1), for the page lists of a
  # workflow and its steps.
  class ListPages < Base
    tool do
      display_name "List Pages"
      description "List a project's pages, newest first: id (for a workflow's or a step's page_ids and " \
                  "edit_page_ids), title, state, latest version, whether chat is on and whether a review is open."
      audience :user
      tags :reviews
      read_only
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::PagesPolicy, project: project)
      pages = Page.where(project: project).order(updated_at: :desc).limit(200).to_a
      open_review = PageReview.where(page_id: pages.map(&:id), state: "open").distinct.pluck(:page_id).to_set
      success(pages: pages.map { |page| row(page, open_review.include?(page.id)) })
    end

    private

    def row(page, review_open)
      { id: page.id, public_id: page.public_id, title: page.title, state: page.state.to_s, live: page.live?,
        latest_version: page.latest_version, chat_enabled: page.chat_enabled?, review_open: review_open,
        expires_at: page.expires_at&.iso8601 }
    end
  end
end

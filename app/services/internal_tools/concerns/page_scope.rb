# frozen_string_literal: true

module InternalTools
  module Concerns
    # Finds the page a page tool names (its id as the workspace shows it,
    # /workspace/pages/<id>/) and checks what this session may do with it
    # (docs/design/interactive-pages.md §6.5): a page of the session's own project,
    # live, given to the session with edit access, or the page agent's own page.
    module PageScope
      PAGE_ID_PARAM = "The page's id, as in /workspace/pages/<id>/ and in the Pages section of your context."

      private

      def find_live_page
        id = params[:page_id].to_s.strip.downcase
        return nil if id.blank? || project.nil?

        Page.live.find_by(project_id: project.id, public_id: id)
      end

      def editable_page
        page = find_live_page
        return nil unless page

        page if session.page_agent_page_id == page.id || Pages::Inputs.editable?(session, page)
      end

      def page_unavailable
        refusal = project && Pages::Availability.refusal(project)
        refusal || "No page with that id that this session can edit"
      end

      # `url` is the page's public address; the rest are screens in Flow, for members. They come with
      # the page, not in every session's context, so an agent writing a pull request or a commit is not
      # handed the company's Flow address to paste into it.
      def page_json(page, **extra)
        { page_id: page.public_id, title: page.title, url: page.url, flow_url: FlowLinks.page(page),
          **run_links, version: page.latest_version, path: Pages::Workspace.content_dir(page) }.merge(extra).to_json
      end

      def run_links
        task = workflow_run&.board_task
        { task_url: task && FlowLinks.task(task), run_url: workflow_run && FlowLinks.run(workflow_run) }.compact
      end

      def snapshot(folder)
        Pages::Snapshot.read!(session, folder)
      end
    end
  end
end

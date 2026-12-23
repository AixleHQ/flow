# frozen_string_literal: true

module InternalTools
  # Makes a new page on the pages domain, with a folder of the workspace as its canvas's
  # version 1 or with no canvas (docs/design/interactive-pages.md §6.4). The page gets its
  # password at creation; the agent gets the address without it, and a person hands out
  # the link.
  class PageCreate < Base
    include Concerns::PageScope

    tool do
      display_name "Create Page"
      description "Create a page on the pages domain, behind a password a person hands out. With folder, that " \
                  "folder of your workspace (one index.html and everything it loads, no network) is the page's " \
                  "canvas, version 1; it then is in /workspace/pages/<id>/content/, where you change it and call " \
                  "page_publish for the next version. Without folder the page has no canvas: a chat, or an app " \
                  "its page agent serves (page_chat_enable turns the chat on). Returns the page's id and address " \
                  "(never the password). Only use this tool when your instructions ask you to publish a page."
      tags :pages
      availability ->(ctx) { ctx.project.present? && Pages::Urls.enabled? }
      unavailable_message Pages::Availability::REFUSAL
      param :title, type: :string, required: true, description: "The page's title, shown to its visitors."
      param :folder, type: :string,
                     description: "The folder to publish as the canvas, inside /workspace (e.g. " \
                                  "/workspace/outputs/design). Leave it out for a page without a canvas."
      param :brief, type: :string, description: "What the page is for and who its visitors are."
      param :expires_at, type: :string,
                         description: "When the page stops being served: #{Pages::Expiry::FORMAT}. Leave it out " \
                                      "for #{Settings.pages.expiry_days} days from now, unless your instructions " \
                                      "say how long the page is needed."
      param :shared_with_company, type: :boolean,
                                  description: "Show the page to every member of the company, who read it signed in " \
                                               "to Flow, without the password. Default false; pass true only when " \
                                               "your instructions ask for it."
    end

    def execute
      refusal = project ? Pages::Availability.refusal : "No project in the current context"
      return error(refusal) if refusal
      return error("title is required") if params[:title].to_s.strip.blank?

      tarball = snapshot(params[:folder]) if params[:folder].present?
      page = build_page
      return error(page.errors.full_messages.to_sentence) unless page.save

      if tarball
        begin
          Pages::Bundle.ingest!(page: page, tarball: tarball, source: "create", session: session)
        rescue Pages::Bundle::Invalid => e
          page.destroy
          return error(e.message)
        end
      end
      SessionPage.create!(terminal_session: session, page: page, access: "edit")
      copy_into_workspace(page) if tarball
      success(page_json(page.reload, expires_at: page.expires_at&.iso8601,
                        shared_with_company: page.shared_with_company?))
    rescue Pages::Snapshot::Failed, Pages::Expiry::Invalid => e
      error(e.message)
    end

    private

    def build_page
      run = workflow_run
      Page.new(
        project: project, title: params[:title].to_s.strip.truncate(200), brief: params[:brief].to_s.strip.presence,
        owner: run&.user || session_user, created_by: session_user, author_session: session,
        author_step_run: step_run, workflow_run: run, board_task: run&.board_task,
        setup_step: (step_run&.step unless draft_test_run?),
        shared_with_company: ActiveModel::Type::Boolean.new.cast(params[:shared_with_company]) || false, **Pages::Expiry.attrs(params)
      )
    end

    def copy_into_workspace(page)
      source = Pages::Snapshot.workspace_path(params[:folder])
      target = Pages::Workspace.content_dir(page)
      script = "mkdir -p #{Shellwords.escape(target)} && cp -a #{Shellwords.escape(source)}/. #{Shellwords.escape(target)}/"
      ContainerRuntime.for_session(session).exec(session.container_id, [ "sh", "-c", script ], timeout: 60)
    rescue StandardError => e
      Rails.logger.warn("[PageCreate] session=#{session.id} could not copy the page into the workspace: #{e.message}")
    end
  end
end

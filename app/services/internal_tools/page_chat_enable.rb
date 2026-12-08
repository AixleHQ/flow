# frozen_string_literal: true

module InternalTools
  # Turns chat on for a page this step's run made or has as an edit input
  # (docs/design/interactive-pages.md §6.5, "Chat turned on by a step"). The page agent
  # takes this step's setup and runs as the run's owner, who is told.
  class PageChatEnable < Base
    include Concerns::PageScope

    tool do
      display_name "Turn On Page Chat"
      description "Turn chat on for a page this run made or that you can edit: visitors with the page's password " \
                  "can then talk to a page agent that takes this step's setup (agent, instructions, tools) and " \
                  "runs as the run's owner. Only use this tool when your instructions ask for it."
      tags :pages
      availability ->(ctx) { ctx.project.present? && Pages::Availability.enabled_for?(ctx.project) }
      unavailable_message "Interactive pages are off for this project."
      param :page_id, type: :string, required: true, description: PAGE_ID_PARAM
    end

    def execute
      require_workflow_context!
      return error("A test run of a draft cannot turn a page's chat on") if draft_test_run?

      page = find_live_page
      return error(page_unavailable) unless page && (page.workflow_run_id == workflow_run.id || Pages::Inputs.editable?(session, page))
      return success(page_json(page, chat: true)) if page.chat_enabled? && page.setup_step_id == step_run.step_id

      runtime = Pages::AgentSetup.new(page.tap { |p| p.assign_attributes(setup_step: step_run.step, owner: workflow_run.user) }).call.runtime
      unless Page::CHAT_RUNTIMES.include?(runtime)
        return error("Chat is available for Claude Code steps only; this step runs #{runtime}")
      end

      page.update!(chat_enabled: true, chat_enabled_via: "step", setup_step: step_run.step, owner: workflow_run.user)
      record_activity(page)
      PageMailer.chat_enabled(page.id, step_run.step_id).deliver_later
      Pages::Events.state(page)
      success(page_json(page, chat: true))
    end

    private

    def record_activity(page)
      task = workflow_run.board_task
      return unless task

      BoardActivity.create!(board: task.board, board_task: task, event_type: :page_chat_enabled, actor: workflow_run.user,
                            actor_type: :agent,
                            metadata: { "page_title" => page.title, "page_id" => page.public_id, "step_name" => step_run.step.name })
      BoardRefresh.request(task.board)
    end
  end
end

# frozen_string_literal: true

module PersonalTools
  # A page's settings, changed by a member through their own agent, as in the page's
  # settings in Flow (docs/design/interactive-pages.md §6.6).
  class UpdatePage < Base
    include PageSupport

    tool do
      display_name "Update Page"
      description "Change a page's settings; only the fields you pass change. `chat_enabled: true` makes you " \
                  "the page's owner: its page agent runs as you, on your agent subscription. `setup_step_id` " \
                  "names the workflow step the agent takes its setup from. `state: off` stops serving the " \
                  "page and stops its agent; `enabled` turns it back on. `regenerate_password` locks out " \
                  "every link and browser holding the old one."
      audience :user
      tags :reviews
      returns page: "ToolOutputs::PageResource"
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
      param :page_id, type: :integer, required: true, description: PAGE_ID_PARAM
      param :title, type: :string, description: "The page's title, shown to its visitors."
      param :brief, type: :string, description: "What the page is for and who its visitors are."
      param :chat_enabled, type: :boolean, description: "Turn the chat on or off."
      step = param :setup_step_id, type: :integer, description: "#{SETUP_STEP_PARAM} Pass null to drop the step."
      step["type"] = %w[integer null]
      suspend = param :suspend_after_minutes, type: :integer,
                                              description: "Suspend the page agent this long after its session " \
                                                           "starts or wakes, 15 to 1380; null means 23 hours."
      suspend["type"] = %w[integer null]
      param :state, type: :string, enum: %w[enabled off], description: "Serve the page, or stop serving it."
      param :regenerate_password, type: :boolean, description: "Give the page a new password."
    end

    def execute
      project = find_project!
      authorize_pages!(project, :update?)
      page = find_page!(project)

      return error(page.errors.full_messages.to_sentence) unless Pages::PageSettings.update(page, attrs(project))

      chat!(page) unless params[:chat_enabled].nil?
      if ActiveModel::Type::Boolean.new.cast(params[:regenerate_password])
        page.regenerate_password!
        Pages::Events.state(page)
      end
      success(page: ToolOutputs::PageResource.new(page.reload).to_h)
    rescue Refused, ActiveRecord::RecordInvalid => e
      error(e.message)
    end

    private

    def attrs(project)
      attrs = params.slice(:title, :brief, :state, :suspend_after_minutes).to_h
      attrs["title"] = attrs["title"].to_s.strip if attrs.key?("title")
      attrs["brief"] = attrs["brief"].to_s.strip.presence if attrs.key?("brief")
      attrs["setup_step"] = find_setup_step!(project) if params.key?(:setup_step_id)
      attrs
    end

    def chat!(page)
      Pages::PageSettings.chat!(page, enabled: ActiveModel::Type::Boolean.new.cast(params[:chat_enabled]), user: user)
    end
  end
end

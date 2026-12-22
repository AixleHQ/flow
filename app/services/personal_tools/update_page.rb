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
                  "every link and browser holding the old one. `shared_with_company: true` lists the page " \
                  "under Pages for every member of the company, who read it on the pages domain without " \
                  "the password; people from a partner agency do not see it. `password_access: false` " \
                  "makes the page open in Flow only, for people signed in who can open the project (and the " \
                  "company, when shared with it): its password and every link with it stop working for good; " \
                  "`true` gives it a new password."
      audience :user
      tags :reviews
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
      param :shared_with_company, type: :boolean, description: "Show the page to everyone in the company, or stop."
      param :expires_at, type: :string,
                         description: "When the page stops being served: #{Pages::Expiry::FORMAT}. A later one " \
                                      "serves an expired page again."
      param :password_access, type: :boolean, description: "Let anyone with the password open the page, or only people signed in to Flow."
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
      success(page: PageRow.call(page.reload))
    rescue Refused, Pages::Expiry::Invalid, ActiveRecord::RecordInvalid => e
      error(e.message)
    end

    private

    def attrs(project)
      attrs = params.slice(:title, :brief, :state, :suspend_after_minutes, :shared_with_company, :password_access).to_h
      attrs["title"] = attrs["title"].to_s.strip if attrs.key?("title")
      attrs["brief"] = attrs["brief"].to_s.strip.presence if attrs.key?("brief")
      attrs["setup_step"] = find_setup_step!(project) if params.key?(:setup_step_id)
      attrs.merge(Pages::Expiry.attrs(params).stringify_keys)
    end

    def chat!(page)
      Pages::PageSettings.chat!(page, enabled: ActiveModel::Type::Boolean.new.cast(params[:chat_enabled]), user: user)
    end
  end
end

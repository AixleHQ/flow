# frozen_string_literal: true

module PersonalTools
  # A page made by a member through their own agent (docs/design/interactive-pages.md
  # §6.6), owned by them as one made with New page in Flow is.
  class CreatePage < Base
    include PageSupport

    tool do
      display_name "Create Page"
      description "Create a page on the pages domain, owned by you, behind a password. Its canvas is `html` " \
                  "(one self-contained HTML file) or `upload_id` (a folder, see create_page_upload); with " \
                  "neither the page has no canvas, only a chat. `chat_enabled` turns on a chat whose page " \
                  "agent runs as you, on your agent subscription: with `setup_step_id` it takes that workflow " \
                  "step's setup, without one it has only the brief and the page. Returns the page with its " \
                  "password and the link that carries it, to hand to the page's visitors."
      audience :user
      tags :reviews
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
      param :title, type: :string, required: true, description: "The page's title, shown to its visitors."
      param :brief, type: :string, description: "What the page is for and who its visitors are. The page agent reads it."
      param :html, type: :string, description: HTML_PARAM
      param :upload_id, type: :string, description: UPLOAD_ID_PARAM
      param :chat_enabled, type: :boolean, description: "Turn the chat on. Default false."
      param :setup_step_id, type: :integer, description: SETUP_STEP_PARAM
      param :expires_at, type: :string,
                         description: "When the page stops being served: #{Pages::Expiry::FORMAT}. " \
                                      "#{Settings.pages.expiry_days} days from now by default."
    end

    def execute
      project = find_project!
      authorize_pages!(project, :create?)
      title = params[:title].to_s.strip
      return error("title is required") if title.empty?

      step = find_setup_step!(project)
      tarball = canvas_tarball(project)
      page = build_page(project, title, step)
      return error(page.errors.full_messages.to_sentence) unless page.save

      publish(page, tarball) if tarball
      success(page: PageRow.call(page.reload))
    rescue Refused, Pages::Bundle::Invalid, Pages::Expiry::Invalid => e
      error(e.message)
    end

    private

    def build_page(project, title, step)
      chat = ActiveModel::Type::Boolean.new.cast(params[:chat_enabled]) || false
      Page.new(project: project, title: title.truncate(200), brief: params[:brief].to_s.strip.presence,
               owner: user, created_by: user, setup_step: step, chat_enabled: chat,
               chat_enabled_via: ("person" if chat), **Pages::Expiry.attrs(params))
    end

    def publish(page, tarball)
      Pages::Bundle.ingest!(page: page, tarball: tarball, source: "manual")
      discard_upload
    rescue Pages::Bundle::Invalid
      page.destroy
      raise
    end
  end
end

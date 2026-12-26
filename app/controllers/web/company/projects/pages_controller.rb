# frozen_string_literal: true

# Pages in Flow (docs/design/interactive-pages.md §6.6): the project's Pages section and
# a page's screen. Members open a page here without its password: the chat goes through
# the app with the Flow session, and only the canvas is framed, through a signed URL.
class Web::Company::Projects::PagesController < Web::Company::Projects::ApplicationController
  MESSAGES_SHOWN = 300
  REVIEWS_SHOWN = 10
  REVIEWS_LISTED = 200

  before_action :require_pages_available, only: %i[create]
  before_action :load_page, except: %i[index create]

  def index
    pages = Page.where(project: current_project).includes(:owner, :current_session, :board_task, setup_step: :workflow)
                .order(updated_at: :desc)
    render inertia: "Projects/Pages/PagesPage", props: {
      pages: pages.map { |page| PageResource.new(page).to_h },
      available: Pages::Urls.enabled?,
      unavailable_reason: Pages::Availability.refusal,
      reviews: review_rows,
      steps: -> { setup_steps },
      expiry_days: Settings.pages.expiry_days.to_i
    }
  end

  def show
    read_notifications_about(*reviews_shown)
    version = selected_version
    render inertia: "Projects/Pages/PageScreen", props: {
      page: PageResource.new(@page).to_h,
      messages: -> { transcript.map { |message| PageMessageResource.new(message).to_h } },
      versions: -> { @page.versions.map { |v| PageVersionResource.new(v).to_h } },
      canvas_version: version&.number,
      canvas_url: version && Pages::Urls.canvas_url(@page, version.number),
      canvas_origin: Pages::Urls.canvas_origin(@page),
      documents: version ? Pages::Documents.props(@page, version) : [],
      reviews: -> { reviews_shown.map { |review| review_props(review) } },
      review_work: -> { review_work },
      reach: -> { reach },
      steps: -> { setup_steps },
      expiry_days: Settings.pages.expiry_days.to_i,
      cable_stream: inertia_cable_stream(@page)
    }
  end

  def create
    page = Page.new(project: current_project, title: params[:title].to_s.strip, brief: params[:brief].to_s.strip.presence,
                    owner: current_user, created_by: current_user, setup_step: project_step(params[:setup_step_id]),
                    **Pages::Expiry.attrs(params))
    page.chat_enabled = ActiveModel::Type::Boolean.new.cast(params[:chat_enabled]) || false
    page.chat_enabled_via = "person" if page.chat_enabled
    if page.save
      redirect_to company_project_page_path(current_project, page), notice: "Page created"
    else
      redirect_to company_project_pages_path(current_project), alert: page.errors.full_messages.to_sentence
    end
  rescue Pages::Expiry::Invalid => e
    redirect_to company_project_pages_path(current_project), alert: e.message
  end

  def update
    attrs = params.permit(:title, :brief, :suspend_after_minutes, :state, :shared_with_company, :password_access).to_h
    attrs["suspend_after_minutes"] = attrs["suspend_after_minutes"].presence&.to_i if attrs.key?("suspend_after_minutes")
    attrs["setup_step"] = project_step(params[:setup_step_id]) if params.key?(:setup_step_id)
    attrs.merge!(Pages::Expiry.attrs(params))
    if Pages::PageSettings.update(@page, attrs)
      redirect_back fallback_location: page_path, notice: "Page updated"
    else
      redirect_back fallback_location: page_path, alert: @page.errors.full_messages.to_sentence
    end
  rescue Pages::Expiry::Invalid => e
    redirect_back fallback_location: page_path, alert: e.message
  end

  # Show, regenerate or set the password (§6.3). Answers JSON: the password never
  # rides in Inertia props.
  def password
    return render_json_error(:conflict, "password_access_off", "This page opens in Flow only") unless @page.password_access?

    case params[:op].to_s
    when "regenerate" then @page.regenerate_password!
    when "set"
      value = params[:password].to_s
      if value.length < Page::MIN_PASSWORD_LENGTH
        return render_json_error(:unprocessable_content, "password_too_short", "At least #{Page::MIN_PASSWORD_LENGTH} characters")
      end

      @page.update!(password: value)
    end
    Pages::Events.state(@page) if params[:op].present?
    render json: { password: @page.password, link: @page.link_with_password, password_version: @page.password_version }
  end

  # The App tab (§6.5): an entry link to the live app, minted when the tab opens.
  def app
    unless @page.live? && Pages::AppTarget.available?(@page)
      return render_json_error(:not_found, "app_not_open", "This page has no app open")
    end

    render json: { url: Pages::Urls.app_entry_url(@page) }
  end

  def chat
    enabled = ActiveModel::Type::Boolean.new.cast(params[:enabled]) || false
    step = params.key?(:setup_step_id) ? project_step(params[:setup_step_id]) : @page.setup_step
    Pages::PageSettings.chat!(@page, enabled: enabled, user: current_user, setup_step: step)
    redirect_back fallback_location: page_path, notice: @page.chat_enabled? ? "Chat is on" : "Chat is off"
  end

  def suspend
    Pages::Agent.suspend(@page)
    redirect_back fallback_location: page_path, notice: "Suspending the page agent"
  rescue TerminalSession::InvalidStateError => e
    redirect_back fallback_location: page_path, alert: e.message
  end

  def wake
    notice = @page.current_session&.suspended? ? "Waking the page agent" : "Starting the page agent"
    Pages::Agent.ensure_running(@page)
    redirect_back fallback_location: page_path, notice: notice
  rescue Pages::Agent::Refused => e
    redirect_back fallback_location: page_path, alert: e.message
  end

  def reset
    Pages::Agent.reset(@page)
    redirect_back fallback_location: page_path, notice: "The conversation starts over"
  end

  # Disable: the page stops being served and its agent stops. Turning it back on is an update.
  def destroy
    @page.update!(state: "off")
    Pages::Agent.stop(@page)
    Pages::Events.state(@page)
    redirect_to company_project_pages_path(current_project), notice: "Page disabled"
  end

  def create_message
    return redirect_back(fallback_location: page_path, alert: "Chat is off on this page") unless @page.live? && @page.chat_enabled?

    text = params[:text].to_s.strip
    notes = Pages::Comments.notes(params[:notes])
    refusal = Pages::Comments.refusal(notes) || ("Write a message" if text.blank? && notes.empty?)
    return redirect_back(fallback_location: page_path, alert: refusal) if refusal

    message = @page.messages.create(n: @page.next_message_number!, role: "member", author_name: current_user.name,
                                    user: current_user, body: Pages::Comments.body(text, notes), notes: notes,
                                    reply_to_n: Pages::Threads.root(@page, params[:reply_to]),
                                    via: params[:via] == "canvas" ? "canvas" : "flow",
                                    state: "queued",
                                    canvas_version: params[:canvas_version].presence&.to_i,
                                    conversation: @page.conversation_number)
    return redirect_back(fallback_location: page_path, alert: message.errors.full_messages.to_sentence) unless message.persisted?

    Pages::Events.message(message)
    Pages::DeliveryJob.kick("messages", @page.id)
    redirect_back fallback_location: page_path
  end

  private

  def load_page
    @page = Page.where(project: current_project).find(params[:id])
  end

  def page_path
    company_project_page_path(current_project, @page)
  end

  def require_pages_available
    refusal = Pages::Availability.refusal
    redirect_to company_project_pages_path(current_project), alert: refusal if refusal
  end

  def selected_version
    number = params[:v].presence&.to_i
    (number && @page.versions.find_by(number: number)) || @page.latest
  end

  def transcript
    @page.messages.current_conversation(@page).order(n: :desc).limit(MESSAGES_SHOWN).to_a.reverse
  end

  def project_steps
    Pages::PageSettings.steps(current_project).includes(:workflow).order("workflows.name", :position)
  end

  def project_step(id)
    return nil if id.blank?

    project_steps.find_by(id: id)
  end

  def setup_steps
    project_steps.map { |step| { id: step.id, name: step.name, workflow_name: step.workflow.name, workflow_id: step.workflow_id } }
  end

  # The newest reviews of the page, and the one a link names.
  def reviews_shown
    @reviews_shown ||= begin
      reviews = @page.reviews.includes(:requested_by, :closed_by, :board_task, :submissions, step_run: :step,
                                       gate: %i[on_pass_column on_fail_column])
      shown = reviews.order(created_at: :desc).limit(REVIEWS_SHOWN).to_a
      named = params[:review].present? && shown.none? { |review| review.id == params[:review].to_i }
      shown += reviews.where(id: params[:review]).to_a if named
      shown
    end
  end

  # What works on the feedback of the review closed last: a run on its task, or the
  # interactive session that asked. Nil once a version is newer than the verdict.
  def review_work
    review = reviews_shown.first
    return nil if review.nil? || review.open?
    return nil if review.closed_at && @page.latest && @page.latest.created_at > review.closed_at

    run = review.board_task&.workflow_runs&.active&.order(created_at: :desc)&.first
    column = review.board_task&.board_column&.name
    { run_id: run&.id, session_id: (review.session_id if review.session_reachable?), task_column: column }
  end

  def review_rows
    reviews = PageReview.where(project: current_project)
                        .includes(:page, :requested_by, :closed_by, :board_task, :submissions, step_run: :step,
                                  gate: %i[on_pass_column on_fail_column])
                        .order(created_at: :desc).limit(REVIEWS_LISTED)
    reviews.map do |review|
      from_visitors = review.submissions.reject(&:verified?)
      PageReviewResource.new(review).to_h.merge(
        reviewed_by_me: review.submissions.any? { |submission| submission.user_id == current_user.id },
        visitor_reviews: from_visitors.size, visitor_verdict: from_visitors.last&.verdict&.to_s
      )
    end
  end

  def review_props(review)
    PageReviewResource.new(review).to_h.merge(
      submissions: review.submissions.map { |submission| PageReviewSubmissionResource.new(submission).to_h }
    )
  end

  # What visitors can reach (§6.5): everything the page agent can read and write, worked
  # out from the setup step now, or the page's own tools alone without one. A statement,
  # not a form.
  def reach
    return nil unless @page.owner

    setup = Pages::AgentSetup.for(@page).resources
    {
      # Every page agent can also close its page's review (`review_complete`, by injection).
      tools: (Tool.where(id: setup[:tool_ids]).pluck(:name) + %w[review_complete]).uniq.sort,
      skills: Skill.where(id: setup[:skill_ids]).order(:name).pluck(:name),
      mcp_servers: MCPServer.where(id: setup[:mcp_server_ids]).order(:name).pluck(:name),
      repositories: Repository.where(id: setup[:repository_ids]).order(:full_name).pluck(:full_name),
      config_items: ConfigItem.where(id: setup[:config_item_ids]).order(:name).pluck(:name),
      assets: Asset.where(id: setup[:input_asset_ids]).order(:name).pluck(:name),
      pages: Page.where(id: setup[:page_inputs].keys).order(:title).pluck(:title)
    }
  rescue StandardError => e
    Rails.logger.warn("[PagesController] reach for page=#{@page.id} failed: #{e.message}")
    nil
  end
end

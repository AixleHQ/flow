# frozen_string_literal: true

module Admin
  class ApplicationController < Administrate::ApplicationController
    include AuthConcern

    helper_method :current_user, :true_user, :impersonated?

    before_action :authenticate_admin!

    # Pages only looked at are left out of the operator trail, except where a
    # controller sets this: the pages that show a customer's sessions, files,
    # tool output and credentials.
    class_attribute :reads_recorded, default: false

    # After the gate, so a request it turns away is not written down as an operator's.
    around_action :record_operator_action, if: -> { reads_recorded || !(request.get? || request.head?) }

    # Administrate renders HTML only, so a request for any other format has no
    # template and used to end in a 500.
    rescue_from ActionView::MissingTemplate do |error|
      raise error if request.format.html?

      head :not_acceptable
    end

    # Re-add associations skipped via {SkipAdministrateCollectionIncludes} on dashboards — they are
    # still needed on standalone index tables, but redundant on nested Administrate collections.
    # Also preloads what virtual index columns read, so they do not query per row.
    INDEX_COLLECTION_INCLUDES_EXTRAS = {
      "Company" => [ :session_concurrency_limit_row ],
      "Project" => [ :owner, :company ],
      "Step" => [ :workflow ],
      "TaskComment" => [ :board_task ],
      "BoardColumn" => [ :project ],
      "ToolFile" => [ :tool ],
      "BoardTask" => [ :project, :board_column ],
      "StepRun" => [ :workflow_run ],
      "SubStepRun" => [ :step_run ],
      "Repository" => [ :integration ],
      "SessionLog" => [ :terminal_session ],
      "SubStep" => [ :step ],
      "TaskAsset" => [ :board_task ],
      "WorkflowRunAsset" => [ :workflow_run ],
      "ColumnWorkflowBinding" => [ :workflow ]
    }.freeze

    INVITATION_FAILURES_LISTED = 5

    # Hidden from the navigation while the program is off (docs/design/agency-partners.md §9.15).
    AGENCY_MODELS = [ Agency, AgencyClientRequest ].freeze

    def records_per_page
      params[:per_page] || 20
    end

    # An operator has no page in /admin (Admin::UsersController#scoped_resource), so
    # a field naming one shows their name instead of a link to a missing page.
    def authorized_action?(resource, action)
      return false if resource.is_a?(User) && resource.super_admin?
      return false if AGENCY_MODELS.include?(resource.is_a?(Class) ? resource : resource.class) && !Agencies.enabled?

      super
    end

    # administrate-field-jsonb edits a jsonb column as JSON text, and a String
    # assigned to a jsonb column is stored as a JSON string rather than parsed: an
    # object became a string of itself on the first save, and every later save
    # quoted it again. The text is parsed here; a blank or `null` editor means the
    # column's default. Text that is not JSON leaves the column as it was.
    def resource_params
      permitted = super
      jsonb_attributes.each do |attribute|
        text = permitted[attribute]
        next unless text.is_a?(String)

        permitted[attribute] = parse_jsonb(attribute, text)
      rescue JSON::ParserError
        permitted.delete(attribute)
        flash[:alert] = "#{attribute.to_s.humanize} was not valid JSON and was left as it was."
      end
      permitted
    end

    def jsonb_attributes
      dashboard.class::ATTRIBUTE_TYPES.filter_map do |attribute, type|
        field = type.respond_to?(:deferred_class) ? type.deferred_class : type
        attribute if field <= Administrate::Field::JSONB
      end
    end

    def parse_jsonb(attribute, text)
      value = JSON.parse(text) if text.strip.present?
      value.nil? ? resource_class.column_defaults[attribute.to_s] : value
    end

    def apply_collection_includes(relation)
      includes = dashboard.collection_includes
      if action_name == "index"
        extras = INDEX_COLLECTION_INCLUDES_EXTRAS[resource_class.name] || []
        includes = (includes + extras).uniq
      end
      return relation if includes.empty?

      relation.includes(*includes)
    end

    private

    # Remembered for the trail: the record a create built.
    def new_resource(...)
      @new_resource = super
    end

    # Names the record an action worked on, for an action that finds or builds it
    # without requested_resource or new_resource.
    def acted_on(record)
      @acted_on = record
    end

    def record_operator_action
      operator = true_user
      failure = nil
      yield
    rescue StandardError => e
      failure = e
      raise
    ensure
      status = failure ? ActionDispatch::ExceptionWrapper.status_code_for_exception(failure.class.name) : response.status
      OperatorTrail.record(request:, endpoint: "#{controller_path}##{action_name}", status:,
                           operator:, email: operator&.email, subject: operator_action_subject)
    end

    def operator_action_subject
      @acted_on || @requested_resource || (@new_resource if @new_resource&.persisted?)
    end

    # The flash travels in the session cookie, which holds 4 KB: a long pasted
    # list is counted, not echoed. Who was invited shows on the invitations page.
    def invitation_flash(results)
      sent, failed = results.partition(&:sent?)
      unsent, refused = failed.partition(&:unsent?)
      messages = {}
      messages[:notice] = "Invitations sent to #{helpers.pluralize(sent.size, 'address')}." if sent.any?
      alerts = []
      alerts << "Not invited: #{list_invitation_failures(refused.map(&:message), '; ')}." if refused.any?
      if unsent.any?
        alerts << "Invited, but the email could not be sent to #{list_invitation_failures(unsent.map(&:email), ', ')}. " \
                  "Re-send it from Members below."
      end
      messages[:alert] = alerts.join(" ") if alerts.any?
      messages
    end

    def list_invitation_failures(items, separator)
      listed = items.first(INVITATION_FAILURES_LISTED)
      listed << "#{items.size - listed.size} more" if items.size > listed.size
      listed.join(separator)
    end
  end
end

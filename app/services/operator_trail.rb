# frozen_string_literal: true

# Writes OperatorAction rows: who, what they opened or changed, and the changed
# fields. Secrets are masked by the app's filter_parameters, which also match the
# `encrypted_*` columns secrets are stored in.
module OperatorTrail
  LONGEST_TEXT = 1_000
  ROUTING_PARAMS = %w[controller action authenticity_token _method commit].freeze
  # Associations that lead from a record towards the company that owns it.
  OWNERS = %i[project scope owner terminal_session tool board_task board workflow_run workflow asset step_run].freeze

  module_function

  # A failed write is reported, not raised: the trail must not take /admin down.
  def record(request:, endpoint:, status:, operator:, email:, subject: nil)
    OperatorAction.create!(
      operator_id: operator&.id,
      operator_email: email.to_s.truncate(255),
      endpoint:,
      http_method: request.request_method,
      path: request.filtered_path.truncate(2_000),
      status:,
      subject_type: subject&.class&.name,
      subject_id: subject&.id&.to_s,
      subject_label: label(subject),
      company_id: company_id_of(subject),
      request_params: scrub(request.filtered_parameters.except(*ROUTING_PARAMS)),
      record_changes: changes_of(subject),
      remote_address: request.remote_ip,
      request_uuid: request.uuid,
      user_agent: request.user_agent.to_s.truncate(255)
    )
  rescue StandardError => e
    Rails.error.report(e, handled: true, context: { endpoint: })
  end

  # The company a record belongs to, found by walking up OWNERS. A person belongs
  # to a company when they belong to that one alone.
  def company_id_of(record, depth = 0)
    return if record.nil? || depth > 4
    return record.id if record.is_a?(Company)
    return record.company_id if record.respond_to?(:company_id) && record.company_id
    return record.company_memberships.active.pluck(:company_id).uniq.then { |ids| ids.first if ids.one? } if record.is_a?(User)

    owner = OWNERS.lazy.filter_map { |name| record.public_send(name) if record.class.reflect_on_association(name) }.first
    company_id_of(owner, depth + 1)
  end

  def label(record)
    return if record.nil?

    dashboard = "#{record.class.name}Dashboard".safe_constantize
    text = dashboard ? dashboard.new.display_resource(record) : "##{record.id}"
    text.to_s.truncate(255)
  end

  # What the request changed on the record it acted on. A deleted record keeps
  # what it held, so the trail still says what went.
  def changes_of(record)
    return {} unless record.is_a?(ActiveRecord::Base)

    changes = if record.destroyed?
                record.attributes.transform_values { |value| [ value, nil ] }
    else
                record.saved_changes.except("updated_at")
    end
    scrub(parameter_filter.filter(changes))
  end

  def scrub(value)
    case value
    when Hash then value.to_h { |key, item| [ key.to_s, scrub(item) ] }
    when Array then value.map { |item| scrub(item) }
    when String then value.truncate(LONGEST_TEXT)
    when ActionDispatch::Http::UploadedFile then "file #{value.original_filename}"
    else value.as_json
    end
  end

  def parameter_filter
    @parameter_filter ||= ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
  end
end

# frozen_string_literal: true

# One JSON error body, for /api/v1 and the web app's own JSON requests: `code`
# (stable, for a script to branch on), `message` (for a person) and, when the
# error carries data, `details`.
# The codes of /api/v1 are listed under "Errors" in docs/reference/api.md.
module JsonErrorRendering
  private

  def render_json_error(status, code, message, details: nil)
    body = { code: code, message: message }
    body[:details] = details unless details.nil?
    render json: body, status: status
  end

  # A record that failed validation: `message` joins the reasons, `details.fields` has them by field.
  def render_record_errors(record, status: :unprocessable_content, code: "validation_failed")
    render_json_error(status, code, record.errors.full_messages.to_sentence,
                      details: { fields: field_errors(record) })
  end

  def field_errors(record)
    record.errors.to_hash.transform_keys { |attribute| attribute.to_s.camelize(:lower) }
  end
end

# frozen_string_literal: true

# One error body for the JSON API: `code` (stable, for a script to branch on),
# `message` (for a person) and, when the error carries data, `details`.
module ApiErrorRendering
  private

  def render_api_error(status, code, message, details: nil)
    body = { code: code, message: message }
    body[:details] = details unless details.nil?
    render json: body, status: status
  end

  # A record that failed validation: `message` joins the reasons, `details.fields` has them by field.
  def render_record_errors(record, status: :unprocessable_entity)
    render_api_error(status, "validation_failed", record.errors.full_messages.to_sentence,
                     details: { fields: record.errors.to_hash })
  end
end

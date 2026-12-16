# frozen_string_literal: true

# One error body for the JSON API: `code` (stable, for a script to branch on),
# `message` (for a person) and, when the error carries data, `details`.
#
# `legacy` is the body this error answered before the format existed
# (`error`, `errors`, `stepUpUrl`, ...). It stays beside the new fields so current
# clients keep working, and goes in one separate breaking change (#496).
module ApiErrorRendering
  private

  def render_api_error(status, code, message, details: nil, legacy: {})
    body = { code: code, message: message }
    body[:details] = details unless details.nil?
    render json: body.merge(legacy), status: status
  end

  # A refusal that is one sentence. `legacy_as` names the old body: :error (the
  # sentence) or :errors (a list holding it).
  def render_refusal(status, code, message, details: nil, legacy_as: :error)
    legacy = legacy_as == :errors ? { errors: [ message ] } : { error: message }
    render_api_error(status, code, message, details: details, legacy: legacy)
  end

  # A record that failed validation. `legacy_as` names the old body of the
  # endpoint: :error (the reasons as one sentence), :errors (the list) or :both.
  def render_record_errors(record, status: :unprocessable_entity, legacy_as: :errors)
    messages = record.errors.full_messages
    legacy = {}
    legacy[:error] = messages.to_sentence if %i[error both].include?(legacy_as)
    legacy[:errors] = messages if %i[errors both].include?(legacy_as)
    render_api_error(status, "validation_failed", messages.to_sentence,
                     details: { fields: record.errors.to_hash }, legacy: legacy)
  end
end

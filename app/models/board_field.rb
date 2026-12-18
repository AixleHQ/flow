# frozen_string_literal: true

# One field the project's tasks carry besides their built-in ones (docs/design/board-task-fields.md).
# A task keeps its values in `board_tasks.field_values`, keyed by the field's `key`; this
# record says what each key holds and is the only source of truth for the shape of a value.
class BoardField < ApplicationRecord
  TYPES = %w[text number date enum].freeze
  KEY_FORMAT = /\A[a-z][a-z0-9_]{0,39}\z/
  DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/
  NUMBER_FORMAT = /\A-?\d{1,15}(\.\d{1,6})?\z/
  MAX_PER_PROJECT = 50
  MAX_OPTIONS = 50
  MAX_OPTION_LENGTH = 100
  MAX_TEXT_LENGTH = 2000
  MAX_LABEL_LENGTH = 80
  MAX_DESCRIPTION_LENGTH = 500
  NUMBER_LIMIT = 10**15

  class InvalidValue < StandardError; end

  belongs_to :project

  validates :key, presence: true, format: { with: KEY_FORMAT, message: "must start with a lowercase letter and " \
                                                                       "hold only a-z, 0-9 and _ (40 at most)" },
                  uniqueness: { scope: :project_id }
  validates :label, presence: true, length: { maximum: MAX_LABEL_LENGTH }
  validates :field_type, inclusion: { in: TYPES, message: "must be one of #{TYPES.join(', ')}" }
  validates :description, length: { maximum: MAX_DESCRIPTION_LENGTH }
  validates :position, presence: true
  validate :options_fit_type
  validate :key_unchanged, on: :update
  validate :type_unchanged_while_in_use, on: :update
  validate :project_has_room, on: :create

  before_validation :normalize_options
  before_validation :derive_key, on: :create
  before_validation :assign_next_position, on: :create
  after_update :clear_removed_options, if: :saved_change_to_options?
  after_destroy :clear_values
  after_commit :touch_board

  # The key a label gives when none is named: "Start date" -> "start_date".
  def self.labels_for(project_id)
    where(project_id: project_id).pluck(:key, :label).to_h
  end

  def self.key_for(label)
    key = label.to_s.parameterize(separator: "_").delete_prefix("_").first(40).delete_suffix("_")
    key.match?(/\A[a-z]/) ? key : "field_#{key}".first(40).delete_suffix("_")
  end

  # The value as it is stored, or nil for a value that clears the field ("" or nil).
  # Raises InvalidValue, with a message a person or an agent can act on, for anything else
  # this field cannot hold.
  def cast(value)
    return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)

    case field_type
    when "text" then cast_text(value)
    when "number" then cast_number(value)
    when "date" then cast_date(value)
    when "enum" then cast_enum(value)
    end
  end

  def valid_value?(value)
    !value.nil? && cast(value) == value
  rescue InvalidValue
    false
  end

  def tasks_with_value
    project.board_tasks.where("(board_tasks.field_values -> ?) IS NOT NULL", key)
  end

  def display_name = "#{label} (#{key})"

  private

  def cast_text(value)
    text = value.is_a?(Numeric) ? value.to_s : value
    invalid!("must be text") unless text.is_a?(String)
    invalid!("is longer than #{MAX_TEXT_LENGTH} characters") if text.length > MAX_TEXT_LENGTH
    text
  end

  def cast_number(value)
    number = case value
    when Integer then value
    when Float then value.finite? ? value : invalid!("must be a number")
    when String
      invalid!("must be a number like 12 or 4.5") unless value.strip.match?(NUMBER_FORMAT)
      BigDecimal(value.strip)
    else invalid!("must be a number")
    end
    invalid!("must be between -#{NUMBER_LIMIT} and #{NUMBER_LIMIT}") if number.abs >= NUMBER_LIMIT
    number == number.to_i ? number.to_i : number.to_f
  end

  def cast_date(value)
    text = value.is_a?(Date) ? value.iso8601 : value
    invalid!("must be a date written YYYY-MM-DD") unless text.is_a?(String) && text.match?(DATE_FORMAT)
    Date.iso8601(text).iso8601
  rescue Date::Error
    invalid!("must be a date written YYYY-MM-DD")
  end

  def cast_enum(value)
    invalid!("must be one of: #{options.join(', ')}") unless value.is_a?(String) && options.include?(value)
    value
  end

  def invalid!(message)
    raise InvalidValue, "#{display_name} #{message}"
  end

  def normalize_options
    self.options = Array(options).map { |option| option.is_a?(String) ? option.strip : option }.uniq
  end

  def derive_key
    self.key = self.class.key_for(label) if key.blank? && label.present?
  end

  def assign_next_position
    self.position ||= (project&.board_fields&.maximum(:position) || 0) + 1
  end

  def options_fit_type
    if field_type != "enum"
      errors.add(:options, "are only for an enum field") if options.present?
      return
    end

    errors.add(:options, "need at least one choice") if options.empty?
    errors.add(:options, "hold #{MAX_OPTIONS} choices at most") if options.size > MAX_OPTIONS
    return if options.all? { |option| option.is_a?(String) && option.present? && option.length <= MAX_OPTION_LENGTH }

    errors.add(:options, "must be non-empty text of #{MAX_OPTION_LENGTH} characters at most")
  end

  # Agents and step instructions name a field by its key, so a rename would break them silently.
  def key_unchanged
    errors.add(:key, "cannot be changed; add a new field instead") if will_save_change_to_key?
  end

  def type_unchanged_while_in_use
    return unless will_save_change_to_field_type? && tasks_with_value.exists?

    errors.add(:field_type, "cannot change while tasks hold a value for this field")
  end

  def project_has_room
    return unless project && project.board_fields.count >= MAX_PER_PROJECT

    errors.add(:base, "A project holds #{MAX_PER_PROJECT} task fields at most")
  end

  def clear_removed_options
    removed = Array(options_before_last_save) - options
    return if removed.empty?

    tasks_with_value.where("board_tasks.field_values ->> ? IN (?)", key, removed)
                    .update_all([ "field_values = field_values - ?::text", key ])
  end

  def clear_values
    tasks_with_value.update_all([ "field_values = field_values - ?::text", key ])
  end

  def touch_board
    BoardRefresh.request_project(project) if project
  end
end

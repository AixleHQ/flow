# frozen_string_literal: true

module BoardFields
  # A task's field values as lines of an agent's context, labelled and keyed so the agent can
  # both read them and write them back. A value is put on one line and capped: it comes from
  # people, and a line break in it would otherwise start a section of its own in the prompt.
  module ContextLines
    VALUE_LIMIT = 300

    module_function

    def for(task)
      fields = task.project.board_fields.to_a
      return [] if fields.empty?

      values = task.field_values
      set, unset = fields.partition { |field| values.key?(field.key) }
      lines = set.map { |field| "- **#{field.label} (`#{field.key}`):** #{value(values[field.key])}" }
      lines << "- **Fields not set:** #{unset.map { |field| "`#{field.key}` (#{field.field_type})" }.join(', ')}" if unset.any?
      lines
    end

    def value(raw)
      raw.to_s.squish.truncate(VALUE_LIMIT)
    end
  end
end

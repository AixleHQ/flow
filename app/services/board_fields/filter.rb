# frozen_string_literal: true

module BoardFields
  # Narrows a project's tasks by their field values: `{ "start_date" => { "lte" => "2026-12-31" },
  # "stage" => "pilot" }`. A bare value means `eq`; a hash may combine operators, all of which
  # must hold.
  #
  # Nothing a caller sends is ever written into the SQL text. A key is only accepted when it
  # names a field of the project, every value is first cast by that field (so a date filter holds
  # a real date and an enum filter one of its choices) and then bound as a parameter, and the
  # comparison operator comes from OPERATORS, never from the input.
  class Filter
    class Invalid < StandardError; end

    OPERATORS = { "eq" => "=", "gt" => ">", "gte" => ">=", "lt" => "<", "lte" => "<=" }.freeze
    RANGE_OPERATORS = %w[gt gte lt lte].freeze
    OPERATIONS = (OPERATORS.keys + %w[in contains empty]).freeze
    MAX_IN_VALUES = 100

    # `board_tasks.field_values ->> key` reads a value as text: exact for text, enum and dates
    # (YYYY-MM-DD orders as text does). A number is compared as numeric, and only where it is
    # stored as a JSON number, so the cast can never fail on a row.
    TEXT_VALUE = "board_tasks.field_values ->> ?"
    NUMBER_VALUE = "(CASE WHEN jsonb_typeof(board_tasks.field_values -> ?) = 'number' " \
                   "THEN (board_tasks.field_values ->> ?)::numeric END)"
    TEXT_COMPARISONS = OPERATORS.transform_values { |sql| "#{TEXT_VALUE} #{sql} ?" }.freeze
    NUMBER_COMPARISONS = OPERATORS.transform_values { |sql| "#{NUMBER_VALUE} #{sql} ?" }.freeze
    TEXT_IN = "#{TEXT_VALUE} IN (?)".freeze
    NUMBER_IN = "#{NUMBER_VALUE} IN (?)".freeze
    TEXT_CONTAINS = "#{TEXT_VALUE} ILIKE ?".freeze
    EMPTY = "(board_tasks.field_values -> ?) IS NULL"
    NOT_EMPTY = "(board_tasks.field_values -> ?) IS NOT NULL"

    def self.apply(scope, project:, conditions:)
      conditions.blank? ? scope : new(project).apply(scope, conditions)
    end

    def initialize(project)
      @fields = project.board_fields.index_by(&:key)
    end

    def apply(scope, conditions)
      raise Invalid, "fields must be an object of field key => condition" unless conditions.respond_to?(:each_pair)

      conditions.each_pair.reduce(scope) do |narrowed, (key, condition)|
        field = @fields[key.to_s] or raise Invalid, "Unknown field: #{key.to_s.truncate(40)}"
        operations(condition).reduce(narrowed) { |rows, (operation, value)| rows.where(*clause(field, operation, value)) }
      end
    end

    private

    def operations(condition)
      return { "in" => condition } if condition.is_a?(Array)
      return { "eq" => condition } unless condition.respond_to?(:each_pair)

      pairs = condition.each_pair.map { |operation, value| [ operation.to_s, value ] }
      raise Invalid, "A field condition needs at least one of: #{OPERATIONS.join(', ')}" if pairs.empty?

      pairs
    end

    def clause(field, operation, value)
      case operation
      when "empty" then empty_clause(field, value)
      when "in" then in_clause(field, value)
      when "contains" then contains_clause(field, value)
      when *OPERATORS.keys then comparison_clause(field, operation, value)
      else raise Invalid, "Unknown operator for #{field.key}: #{operation.truncate(20)} (use #{OPERATIONS.join(', ')})"
      end
    end

    def comparison_clause(field, operation, value)
      if RANGE_OPERATORS.include?(operation) && !field.field_type.in?(%w[number date])
        raise Invalid, "#{field.display_name} is #{field.field_type}: #{operation} only works on number and date fields"
      end

      cast = cast!(field, value)
      if field.field_type == "number"
        [ NUMBER_COMPARISONS.fetch(operation), field.key, field.key, cast ]
      else
        [ TEXT_COMPARISONS.fetch(operation), field.key, cast ]
      end
    end

    def in_clause(field, values)
      raise Invalid, "#{field.display_name}: in takes a list of values" unless values.is_a?(Array)
      raise Invalid, "#{field.display_name}: in takes #{MAX_IN_VALUES} values at most" if values.size > MAX_IN_VALUES

      casts = values.map { |value| cast!(field, value) }
      if field.field_type == "number"
        [ NUMBER_IN, field.key, field.key, casts.presence || [ nil ] ]
      else
        [ TEXT_IN, field.key, casts.map(&:to_s).presence || [ nil ] ]
      end
    end

    def contains_clause(field, value)
      raise Invalid, "#{field.display_name} is #{field.field_type}: contains only works on text fields" \
        unless field.field_type == "text"

      [ TEXT_CONTAINS, field.key, "%#{ActiveRecord::Base.sanitize_sql_like(cast!(field, value))}%" ]
    end

    def empty_clause(field, value)
      empty = { true => true, "true" => true, false => false, "false" => false }[value]
      raise Invalid, "#{field.display_name}: empty takes true or false" if empty.nil?

      [ empty ? EMPTY : NOT_EMPTY, field.key ]
    end

    def cast!(field, value)
      field.cast(value).tap { |cast| raise Invalid, "#{field.display_name}: a filter value cannot be empty" if cast.nil? }
    rescue BoardField::InvalidValue => e
      raise Invalid, e.message
    end
  end
end

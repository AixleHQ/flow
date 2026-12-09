# frozen_string_literal: true

module TaskBudgets
  # The fields of a budget row a request may write: `<measure>_budget` on a default row,
  # and with `<measure>_unlimited` on a task's own row.
  module Limits
    BUDGET_FIELDS = MEASURES.map { |measure| :"#{measure}_budget" }.freeze
    UNLIMITED_FIELDS = MEASURES.map { |measure| :"#{measure}_unlimited" }.freeze
    TASK_FIELDS = (BUDGET_FIELDS + UNLIMITED_FIELDS).freeze

    module_function

    # A request value as a Hash with symbol keys; anything but an object is refused.
    def object!(value)
      value = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
      raise Invalid, "A budget must be an object of fields" unless value.is_a?(Hash)

      value.symbolize_keys
    end

    # The fields of `allowed` that are present, as a Hash. A limit is nil or a whole number and
    # an unlimited flag is true or false; a value of another type, and a field that is not
    # allowed, are refused, not coerced or dropped.
    def strict!(fields, allowed:)
      fields = object!(fields)
      unknown = fields.keys - allowed
      raise Invalid, "Unknown field: #{unknown.join(', ')}" if unknown.any?

      fields.each do |field, value|
        if UNLIMITED_FIELDS.include?(field)
          raise Invalid, "#{field} must be true or false" unless [ true, false ].include?(value)
        elsif !(value.nil? || value.is_a?(Integer))
          raise Invalid, "#{field} must be a whole number or empty"
        end
      end
    end
  end
end

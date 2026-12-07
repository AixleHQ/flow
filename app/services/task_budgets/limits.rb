# frozen_string_literal: true

module TaskBudgets
  # A limit was refused: the message says why.
  Invalid = Class.new(StandardError)

  module Limits
    module_function

    # A hash of measure => Integer or nil, with every measure present. A value of
    # another type is refused, not coerced.
    def strict!(limits)
      limits = limits.to_unsafe_h if limits.respond_to?(:to_unsafe_h)
      raise Invalid, "A budget must be an object of limits" unless limits.is_a?(Hash)

      limits = limits.symbolize_keys
      unknown = limits.keys - MEASURES
      raise Invalid, "Unknown measure: #{unknown.join(', ')}" if unknown.any?

      MEASURES.index_with do |measure|
        value = limits[measure]
        raise Invalid, "#{measure} limit must be a whole number" unless value.nil? || value.is_a?(Integer)

        value
      end
    end
  end
end

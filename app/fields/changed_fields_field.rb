# frozen_string_literal: true

# OperatorAction#record_changes as rows of field, old value and new value. A masked
# field holds "[FILTERED]" in place of the pair.
class ChangedFieldsField < Administrate::Field::Base
  def rows
    data.to_h.map do |name, values|
      was, now = values.is_a?(Array) ? values : [ values, values ]
      [ name, was, now ]
    end
  end
end

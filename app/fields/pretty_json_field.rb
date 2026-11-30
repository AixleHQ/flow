# frozen_string_literal: true

# A read-only jsonb value, indented.
class PrettyJsonField < Administrate::Field::Base
  def to_s = data.blank? ? "" : JSON.pretty_generate(data)
end

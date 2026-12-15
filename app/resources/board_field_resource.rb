# frozen_string_literal: true

class BoardFieldResource < ApplicationResource
  typelize field_type: BoardField::TYPES, options: "string[]"

  attributes :id, :key, :label, :field_type, :options, :description, :position
end

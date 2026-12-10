# frozen_string_literal: true

module ToolOutputs
  class SkillRowResource < BaseResource
    typelize_from Skill

    attributes :id, :name, :title

    typelize "string | null"
    attribute(:description) { |skill| skill.description&.truncate(200) }

    attributes :package, :source
  end
end

# frozen_string_literal: true

module ToolOutputs
  # get_skill: one project skill with its whole SKILL.md.
  class SkillResource < BaseResource
    typelize_from Skill

    attributes :id, :name, :title, :description, :content, :package, :source, :source_url

    attribute(:origin) { |skill| skill.origin.to_s }

    attributes :current_version_number
  end
end

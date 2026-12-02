# frozen_string_literal: true

# What a picker needs to attach an integration to a workflow, a step or a new session:
# which one it is (name, provider, and a Coder host and machine prefix to tell alike names apart) and whether
# it works. Nothing secret.
class IntegrationPickerResource < ApplicationResource
  typelize :number
  attribute :id do |integration|
    integration.id
  end

  typelize :string
  attribute :name do |integration|
    integration.name
  end

  typelize :string
  attribute :provider do |integration|
    integration.provider.to_s
  end

  typelize :string
  attribute :status do |integration|
    integration.status.to_s
  end

  typelize "string | null"
  attribute :host do |integration|
    integration.coder? ? integration.coder_host : nil
  end

  # The prefix of the workspace names a Coder integration makes (its settings): a Coder
  # integration is told apart by it where the name and host are alike. An older integration
  # has none.
  typelize "string | null"
  attribute :machine_prefix do |integration|
    integration.coder? ? integration.coder_machine_prefix.presence : nil
  end

  # The company's own, or this project's: lists a company-wide one apart from a project's.
  typelize :boolean
  attribute :company_wide do |integration|
    integration.project_id.nil?
  end
end

# frozen_string_literal: true

module ToolOutputs
  class IntegrationRowResource < BaseResource
    typelize_from Integration

    attributes :id, :name

    attribute(:provider) { |integration| integration.provider.to_s }

    typelize "'project' | 'company'"
    attribute(:scope) { |integration| integration.project_id ? "project" : "company" }

    attribute(:status) { |integration| integration.status.to_s }

    typelize :string
    attribute(:host, if: proc { |integration| integration.coder? && !integration.coder_host.nil? }, &:coder_host)
  end
end

# frozen_string_literal: true

class AzureRolePickerResource < ApplicationResource
  typelize :number
  attribute :id do |role|
    role.id
  end

  typelize :string
  attribute :name do |role|
    role.name
  end

  typelize "'app_registration' | 'managed_identity'"
  attribute :kind do |role|
    role.kind
  end

  typelize :string
  attribute :client_id do |role|
    role.client_id
  end

  typelize :string
  attribute :tenant_id do |role|
    role.tenant_id
  end
end

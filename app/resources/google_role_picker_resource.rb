# frozen_string_literal: true

class GoogleRolePickerResource < ApplicationResource
  typelize :number
  attribute :id do |role|
    role.id
  end

  typelize :string
  attribute :name do |role|
    role.name
  end

  typelize "'service_account'"
  attribute :kind do |role|
    role.kind
  end

  typelize :string
  attribute :account_email do |role|
    role.account_email
  end

  typelize "string[]"
  attribute :scopes do |role|
    role.scopes
  end
end

# frozen_string_literal: true

FactoryBot.define do
  factory :azure_role do
    integration factory: %i[integration cloud_access]
    sequence(:name) { |n| "role-#{n}" }
    kind { "app_registration" }
    tenant_id { "0b7c3a5e-1f2d-4c6b-9a8e-3d5f7e9a1b2c" }
    client_id { "6f1e2d3c-4b5a-4968-8776-5a4b3c2d1e0f" }
    subscription_id { nil }
    token_lifetime_seconds { 3600 }
    allow_drafts { false }
  end
end

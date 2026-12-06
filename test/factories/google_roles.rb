# frozen_string_literal: true

FactoryBot.define do
  factory :google_role do
    integration factory: %i[integration cloud_access]
    sequence(:name) { |n| "role-#{n}" }
    kind { "service_account" }
    workload_identity_provider { "projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow" }
    service_account_email { "reports-agent@acme-flow.iam.gserviceaccount.com" }
    scopes { [ "https://www.googleapis.com/auth/spreadsheets" ] }
    token_lifetime_seconds { 3600 }
  end
end

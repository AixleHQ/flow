# frozen_string_literal: true

FactoryBot.define do
  factory :agency do
    sequence(:name) { |n| "Partner #{n}" }

    trait :suspended do
      state { "suspended" }
    end

    trait :terminated do
      state { "terminated" }
    end
  end

  factory :agency_membership do
    agency
    user
    state { "active" }
    accepted_at { Time.current }

    trait :admin do
      role { "admin" }
    end

    trait :invited do
      state { "invited" }
      invited_at { Time.current }
      accepted_at { nil }
    end

    trait :all_clients do
      all_clients { true }
    end
  end

  # Inserted as a row: AgencyAttachment.start! is the path that also lets the
  # agency's people in, and a test that wants that calls it.
  factory :agency_attachment do
    agency
    company
    starts_at { 1.day.ago }
    source { "operator" }
  end

  factory :agency_client_request do
    agency
    kind { "request" }
    company
    sequence(:email) { |n| "client-admin-#{n}@example.com" }

    trait :proposal do
      kind { "proposal" }
      company { nil }
      workspace_name { "Client workspace" }
    end
  end
end

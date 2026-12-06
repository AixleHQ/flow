# frozen_string_literal: true

FactoryBot.define do
  factory :notification do
    user
    company
    kind { "run.failed.mine" }
    params { { "run_id" => 1, "workflow_name" => "Deploy", "project_name" => "Web" } }
    last_occurred_at { Time.current }

    trait :read do
      read_at { Time.current }
    end

    trait :archived do
      archived_at { Time.current }
    end
  end
end

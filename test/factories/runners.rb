# frozen_string_literal: true

FactoryBot.define do
  factory :runner do
    sequence(:name) { |n| "runner-#{n}" }
    company
    created_by { association(:user, company: company) }
    runner_type { :manual }
    max_concurrency { 1 }
    # What every runner of the suites got before `reset` became the default of a new one (runner-coder.md §18.8):
    # `reuse` on a machine, `fresh` on the types that make an environment. Give `reuse_policy: nil` for the type's default.
    reuse_policy { :reuse }

    trait :manual do
      runner_type { :manual }
    end

    # Through a company-wide Coder integration, which any runner of the company may use.
    trait :coder do
      runner_type { :coder }
      reuse_policy { :fresh }
      integration { association(:integration, :coder, company: company) }
      # What Runners::Core::Management.save records for the type.
      capabilities { { "provisionable" => true, "rebuildable" => false } }
    end

    trait :kubernetes do
      runner_type { :kubernetes }
      reuse_policy { :fresh }
      config { { "namespace" => "aixle-runners" } }
    end

    trait :project_runner do
      project { association(:project, company: company, owner: created_by) }
    end
  end
end

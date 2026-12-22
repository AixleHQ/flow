# frozen_string_literal: true

FactoryBot.define do
  factory :step_run do
    workflow_run
    step
    # Written to the column, not through the setter: a step run's state changes only
    # through its events (AASM `no_direct_assignment`).
    transient do
      state { "pending" }
    end
    # Frozen from the run when a step run is created (WorkflowService.enqueue).
    runner_id { workflow_run&.runner_id }

    trait :running do
      state { "running" }
      started_at { Time.current }
    end

    trait :completed do
      state { "completed" }
      started_at { 1.hour.ago }
      completed_at { Time.current }
    end

    trait :failed do
      state { "failed" }
      started_at { 1.hour.ago }
      completed_at { Time.current }
      error_message { "Step execution failed" }
    end

    trait :skipped do
      state { "skipped" }
      started_at { 1.hour.ago }
      completed_at { Time.current }
      skip_reason { "Manually skipped" }
    end

    trait :with_terminal_session do
      terminal_session
    end

    after(:build) { |step_run, evaluator| step_run[:state] = evaluator.state.to_s }
    after(:stub) { |step_run, evaluator| step_run[:state] = evaluator.state.to_s }
  end
end

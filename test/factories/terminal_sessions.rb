# frozen_string_literal: true

FactoryBot.define do
  factory :terminal_session do
    user { nil }     # Default: no user (requires explicit user:)
    project { nil }  # Default: no project

    # Every session carries its tenant: project-bound ones inherit the project's
    # company, and project-less ones (auth_setup) need it stated because they
    # create a per-company, separately-billed agent credential. Set as an
    # attribute so `build(...).save!(validate: false)` gets one too — the column
    # is NOT NULL-checked in the database.
    company_id do
      project&.company_id || user&.company_memberships&.first&.company_id || association(:company).id
    end
    session_type { "auth_setup" }
    agent_type { "claude_code" }
    # The state is not an attribute the factory assigns: a session's state is written
    # only by its events (AASM `no_direct_assignment`). A test that wants a session in
    # a state says so here, and the factory writes the column without the setter.
    transient do
      state { "not_started" }
    end
    route_token { SecureRandom.hex(16) }
    temporal_workflow_id { nil }
    temporal_run_id { nil }
    container_id { nil }
    artifacts_path { nil }
    error_message { nil }
    metadata { {} }
    session_config { {} }
    started_at { nil }
    finishing_at { nil }
    finished_at { nil }
    collected_at { nil }

    after(:build) { |session, evaluator| session[:state] = evaluator.state.to_s }
    after(:stub) { |session, evaluator| session[:state] = evaluator.state.to_s }

    # == Association Traits ==

    trait :with_user do
      user
    end

    trait :with_project do
      project
    end

    # Note: For most tests, pass user: explicitly:
    #   create(:terminal_session, user: user)

    # == Session Type Traits ==

    trait :auth_setup do
      session_type { "auth_setup" }
      project { nil }
    end

    trait :agent_session do
      session_type { "agent_session" }
    end

    trait :aixle_builder do
      session_type { "agent_session" }
      metadata { { "aixle_builder" => true } }
    end

    trait :with_session_config do
      session_config do
        {
          "config_files" => { "CLAUDE.md" => "# Context" },
          "env_vars" => { "NODE_ENV" => "production" }
        }
      end
    end

    # == State Traits ==

    trait :started do
      state { "running" }
      container_id { "container-#{SecureRandom.hex(8)}" }
      route_token { SecureRandom.hex(16) }
      started_at { Time.current }
    end

    trait :running do
      state { "running" }
      container_id { "container-#{SecureRandom.hex(8)}" }
      route_token { SecureRandom.hex(16) }
      started_at { Time.current }
    end

    trait :collected do
      state { "finished" }
      container_id { "container-#{SecureRandom.hex(8)}" }
      artifacts_path { "/tmp/artifacts/#{SecureRandom.hex(8)}.json" }
      started_at { 10.minutes.ago }
      finished_at { 5.minutes.ago }
      collected_at { Time.current }
    end

    trait :finishing do
      state { "finishing" }
      container_id { "container-#{SecureRandom.hex(8)}" }
      route_token { SecureRandom.hex(16) }
      started_at { 5.minutes.ago }
      finishing_at { Time.current }
    end

    trait :failed do
      state { "failed" }
      error_message { "Container failed to start" }
      started_at { 5.minutes.ago }
    end

    trait :cancelled do
      state { "cancelled" }
      started_at { 5.minutes.ago }
    end
  end

  # A non-interactive session of a `manual` runner's machine, in a project of
  # the runner's company. `environment:` is the machine; pass `runner_environment: nil`
  # for a session the machine was not assigned to yet.
  factory :runner_session, parent: :terminal_session do
    transient do
      environment { association(:runner_environment) }
    end

    session_type { "agent_session" }
    mode { "non_interactive" }
    initial_prompt { "go" }
    project { association(:project, :standalone, company: environment.company) }
    user { project.owner }
    runner { environment.runner }
    runner_environment { environment }

    # The session holds its machine, as Runners::Core::Allocation.acquire! leaves it:
    # its ops can be enqueued (Runners::Infrastructure::Operations::Queue.enqueue!).
    trait :holding do
      after(:create) { |session, evaluator| evaluator.environment.update!(current_session: session) }
    end
  end
end

# frozen_string_literal: true

require "test_helper"

class RunnerTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
  end

  test "each type builds a valid runner" do
    %i[manual coder kubernetes].each do |type|
      runner = build(:runner, type, company: @company, created_by: @user)
      assert runner.valid?, "#{type}: #{runner.errors.full_messages.to_sentence}"
    end
  end

  # == validations ==

  test "requires a name, a type, a creator and a positive max_concurrency" do
    runner = Runner.new(company: @company, max_concurrency: 0)

    assert_not runner.valid?
    assert runner.errors.added?(:name, :blank)
    assert runner.errors.added?(:runner_type, :blank)
    assert runner.errors.added?(:created_by, :blank)
    assert runner.errors.of_kind?(:max_concurrency, :greater_than)
  end

  test "a name is unique per scope, ignoring case and deleted runners" do
    create(:runner, company: @company, created_by: @user, name: "Build box")

    assert_not build(:runner, company: @company, created_by: @user, name: "build BOX").valid?
    assert build(:runner, company: @company, created_by: @user, project: @project, name: "Build box").valid?
    assert build(:runner, company: create(:company), name: "Build box").valid?

    Runners::Core::Registration.delete_runner!(create(:runner, company: @company, created_by: @user, project: @project, name: "Project box"))
    assert build(:runner, company: @company, created_by: @user, project: @project, name: "project box").valid?
  end

  test "a runner keeps its own name on update" do
    runner = create(:runner, company: @company, created_by: @user)

    assert runner.update(max_concurrency: 2)
  end

  test "max_environments is positive, and absent on a manual runner" do
    assert_not build(:runner, :coder, company: @company, created_by: @user, max_environments: 0).valid?
    assert build(:runner, :coder, company: @company, created_by: @user, max_environments: 3).valid?

    manual = build(:runner, :manual, company: @company, created_by: @user, max_environments: 3)
    assert_not manual.valid?
    assert manual.errors.added?(:max_environments, :present)
  end

  test "an integration is required on a coder runner and refused on the others" do
    coder = build(:runner, :coder, company: @company, created_by: @user, integration: nil)
    assert_not coder.valid?
    assert coder.errors.added?(:integration, :blank)

    integration = create(:integration, :coder, company: @company)
    manual = build(:runner, :manual, company: @company, created_by: @user, integration: integration)
    assert_not manual.valid?
    assert manual.errors.added?(:integration, :present)
  end

  test "the project must belong to the runner's company" do
    foreign_project = create(:project, :standalone)
    runner = build(:runner, company: @company, created_by: @user, project: foreign_project)

    assert_not runner.valid?
    assert_includes runner.errors[:project], "must belong to the same company"
  end

  # == §2.6: which Coder integration a runner may use ==

  test "a coder runner refuses an integration of another provider" do
    runner = build(:runner, :coder, company: @company, created_by: @user,
                                    integration: create(:integration, :gitlab, company: @company))

    assert_not runner.valid?
    assert_includes runner.errors[:integration], "must be a Coder integration"
  end

  test "a coder runner refuses another company's integration" do
    runner = build(:runner, :coder, company: @company, created_by: @user,
                                    integration: create(:integration, :coder, company: create(:company)))

    assert_not runner.valid?
    assert_includes runner.errors[:integration], "must belong to the same company"
  end

  test "a company runner may use only a company-wide integration" do
    project_integration = create(:integration, :coder, company: @company, project: @project)
    runner = build(:runner, :coder, company: @company, created_by: @user, integration: project_integration)

    assert_not runner.valid?
    assert_includes runner.errors[:integration], "must be company-wide"
  end

  test "a project runner may use a company-wide integration or its own project's, not another project's" do
    company_wide = create(:integration, :coder, company: @company)
    own = create(:integration, :coder, company: @company, project: @project)
    other = create(:integration, :coder, company: @company,
                                         project: create(:project, company: @company, owner: @user))

    assert build(:runner, :coder, company: @company, created_by: @user, project: @project, integration: company_wide).valid?
    assert build(:runner, :coder, company: @company, created_by: @user, project: @project, integration: own).valid?

    runner = build(:runner, :coder, company: @company, created_by: @user, project: @project, integration: other)
    assert_not runner.valid?
    assert_includes runner.errors[:integration], "must be company-wide or this project's"
  end

  # == reuse_policy ==

  test "reuse_policy defaults to reset on manual and coder, and to fresh on kubernetes" do
    defaults = %i[manual coder kubernetes].to_h do |type|
      [ type, create(:runner, type, company: @company, created_by: @user, reuse_policy: nil).reuse_policy ]
    end

    assert_equal({ manual: "reset", coder: "reset", kubernetes: "fresh" }, defaults)
  end

  test "the policy predicates answer for a record and for a raw value" do
    %w[reuse reset fresh].each do |policy|
      runner = build(:runner, :coder, company: @company, created_by: @user, reuse_policy: policy)

      assert_equal policy != "fresh", runner.warm?, "warm? for #{policy}"
      assert_equal policy == "reuse", runner.reuse?, "reuse? for #{policy}"
      assert_equal runner.warm?, Runner.warm_policy?(policy)
      assert_equal runner.reuse?, Runner.reuse_policy?(policy)
    end
    assert_not Runner.warm_policy?(nil)
    assert_not Runner.reuse_policy?(nil)
  end

  test "reuse_policy_of reads the stored policy now" do
    runner = create(:runner, :coder, company: @company, created_by: @user, reuse_policy: :reuse)
    runner.reuse_policy = :fresh

    assert_equal "reuse", Runner.reuse_policy_of(runner.id)
    runner.save!

    assert_equal "fresh", Runner.reuse_policy_of(runner.id)
  end

  test "a manual runner takes reuse and reset, and refuses fresh" do
    assert_equal "reset", create(:runner, :manual, company: @company, created_by: @user, reuse_policy: :reset).reuse_policy

    manual = build(:runner, :manual, company: @company, created_by: @user, reuse_policy: :fresh)
    assert_not manual.valid?
    assert_includes manual.errors[:reuse_policy], "must be reuse or reset on a manual runner"
  end

  test "a coder runner takes reuse, reset and fresh" do
    %i[reuse reset fresh].each do |policy|
      assert_equal policy.to_s, create(:runner, :coder, company: @company, created_by: @user, reuse_policy: policy).reuse_policy
    end
  end

  test "a runner keeps the integration it was created with, and the integration itself stays editable" do
    runner = create(:runner, :coder, company: @company, created_by: @user)
    other = create(:integration, :coder, company: @company)

    runner.integration = other
    assert_not runner.valid?
    assert_includes runner.errors[:integration], "cannot be changed after the runner is created"

    runner.reload
    runner.integration.update!(name: "Renamed")
    assert runner.update(name: "Renamed runner"), runner.errors.full_messages.to_sentence
  end

  test "a given reuse_policy is kept, except reuse and reset on kubernetes, which are refused" do
    assert_equal "fresh", create(:runner, :kubernetes, company: @company, created_by: @user, reuse_policy: :fresh).reuse_policy

    kubernetes = build(:runner, :kubernetes, company: @company, created_by: @user, reuse_policy: :reuse)
    assert_not kubernetes.valid?
    assert_includes kubernetes.errors[:reuse_policy], "must be fresh on a kubernetes runner"
    assert_not build(:runner, :kubernetes, company: @company, created_by: @user, reuse_policy: :reset).valid?
  end

  # == config ==

  test "a config that breaks a type rule is refused by any save, not only through Runners::Save" do
    runner = build(:runner, :manual, company: @company, created_by: @user,
                                     config: { "container" => { "docker_socket" => true } })

    assert_not runner.save
    assert_includes runner.errors[:config],
                    "container.docker_socket requires container.allow_privileged_mounts: it gives the agent root on the machine"
  end

  test "the config checks run when config or the type changes, and not on other saves" do
    runner = create(:runner, :manual, company: @company, created_by: @user)
    stale = { "container" => { "extra_mounts" => [ { "source" => "/srv", "target" => "/out", "writable" => true } ] } }
    Runner.where(id: runner.id).update_all(config: stale)
    runner.reload

    assert runner.update(max_concurrency: 2), runner.errors.full_messages.to_sentence
    assert_not runner.update(config: stale.deep_merge("container" => { "network" => "host" }))
    assert_includes runner.errors[:config], "container.acknowledged_writable_mounts must list /out: it is a writable host mount"
    runner.reload
    runner.runner_type = :kubernetes
    assert_not runner.valid?
    assert runner.errors[:config].any?
  end

  # A stored config that a later, tighter schema refuses must not block the
  # runner's own revoke or delete, which raise on a failed save.
  test "a runner whose stored config no longer passes the checks can still be disabled, enabled, revoked and deleted" do
    stale = { "container" => { "home_mount" => { "writable" => false }, "gpu" => true } }
    revoked = create(:runner, :manual, company: @company, created_by: @user)
    deleted = create(:runner, :manual, company: @company, created_by: @user)
    Runner.where(id: [ revoked.id, deleted.id ]).update_all(config: stale)
    [ revoked, deleted ].each(&:reload)
    assert_not Runners::Infrastructure::ConfigSchema.errors(revoked.config, "manual").empty?

    revoked.disable!
    revoked.enable!
    Runners::Core::Registration.revoke_runner!(revoked)
    Runners::Core::Registration.delete_runner!(deleted)

    assert revoked.reload.revoked?
    assert deleted.reload.deleted?
    assert deleted.revoked?
  end

  test "retired? is true for a revoked or deleted runner, and false for the others, disabled included" do
    assert_not build(:runner).retired?
    assert_not create(:runner, :manual, company: @company, created_by: @user).tap(&:disable!).retired?
    assert create(:runner, :manual, company: @company, created_by: @user).tap(&:revoke!).retired?
    assert create(:runner, :manual, company: @company, created_by: @user).tap { |r| Runners::Core::Registration.delete_runner!(r) }.retired?
    assert Runner.new(deleted_at: Time.current).retired?
  end

  # == the tenant rule (TenantScope) ==

  test "TenantScope owns the company's company-level runners and the project's own, deleted ones included" do
    own = create(:runner, company: @company, created_by: @user, project: @project)
    company_runner = create(:runner, company: @company, created_by: @user)
    deleted = create(:runner, company: @company, created_by: @user, project: @project).tap { |r| Runners::Core::Registration.delete_runner!(r) }
    other_project = create(:runner, company: @company, created_by: @user, project: create(:project, company: @company, owner: @user))
    foreign = create(:runner, company: create(:company))

    assert_equal [ own.id, company_runner.id, deleted.id ].sort, TenantScope.owned(Runner, project: @project).pluck(:id).sort
    assert_equal [ company_runner.id ], TenantScope.owned(Runner, company: @company).pluck(:id)

    tenant = { company_id: @company.id, project_id: @project.id }
    [ own, company_runner, deleted ].each { |runner| assert TenantScope.owns_runner?(runner, **tenant), runner.name }
    [ other_project, foreign ].each { |runner| assert_not TenantScope.owns_runner?(runner, **tenant), runner.name }
    assert_not TenantScope.owns_runner?(company_runner, company_id: nil, project_id: @project.id)
  end

  # == visible_for_project ==

  test "visible_for_project returns the project's runners and the company's, never deleted or foreign ones" do
    own = create(:runner, company: @company, created_by: @user, project: @project)
    company_runner = create(:runner, company: @company, created_by: @user)
    create(:runner, company: @company, created_by: @user, project: create(:project, company: @company, owner: @user))
    create(:runner, company: create(:company))
    create(:runner, :project_runner, company: create(:company))
    Runners::Core::Registration.delete_runner!(create(:runner, company: @company, created_by: @user))
    Runners::Core::Registration.delete_runner!(create(:runner, company: @company, created_by: @user, project: @project))

    assert_equal [ own.id, company_runner.id ].sort, Runner.visible_for_project(@project).pluck(:id).sort
  end

  # == what the database refuses on its own ==

  test "the database refuses rows that skip validations" do
    runner = create(:runner, :manual, company: @company, created_by: @user, project: @project)
    coder = create(:runner, :coder, company: @company, created_by: @user)
    foreign_company = create(:company)
    foreign_integration = create(:integration, :coder, company: foreign_company)
    twin = create(:runner, company: @company, created_by: @user, project: @project)

    [
      [ "runners_max_concurrency_positive", runner, { max_concurrency: 0 } ],
      [ "runners_coder_integration", coder, { integration_id: nil } ],
      [ "runners_coder_integration", runner, { integration_id: coder.integration_id } ],
      [ "runners_manual_no_pool_size", runner, { max_environments: 2 } ],
      [ "runners_max_environments_positive", coder, { max_environments: 0 } ],
      [ "fk_runners_project_company", runner, { company_id: foreign_company.id } ],
      [ "fk_runners_integration_company", coder, { integration_id: foreign_integration.id } ],
      [ "index_runners_on_scope_and_name", twin, { name: runner.name.upcase } ]
    ].each do |constraint, row, values|
      error = assert_raises(ActiveRecord::StatementInvalid, constraint) do
        Runner.transaction(requires_new: true) { Runner.where(id: row.id).update_all(values) }
      end
      assert_includes error.message, constraint
    end
  end

  test "an integration a runner that is not deleted uses is not destroyed" do
    runner = create(:runner, :coder, company: @company, created_by: @user)
    integration = runner.integration

    assert_not integration.destroy
    assert_includes integration.errors.full_messages.to_sentence, %(Runner "#{runner.name}" uses this integration)
    assert Integration.exists?(integration.id)
  end

  test "a runner whose environments the platform makes is provisioned, a manual one is not" do
    assert build(:runner, :coder).provisioned?
    assert_not build(:runner, :manual).provisioned?
    assert_not Runner.new.provisioned?
  end

  test "machine_counts: busy holds a session, total is every machine that is not gone" do
    runner = create(:runner, :manual)
    other = create(:runner, :manual)
    busy = create(:runner_environment, runner: runner)
    create(:runner_session, :holding, environment: busy)
    create(:runner_environment, runner: runner)
    failed = create(:runner_environment, runner: runner)
    Runners::Adapters::Manual.new.fail!(failed, "boom")
    create(:runner_environment, runner: runner, state: :gone)

    counts = Runner.includes(:environments).where(id: [ runner.id, other.id ]).index_by(&:id)

    assert_equal({ busy: 1, total: 3 }, Runners::Core::Management.machine_counts(counts[runner.id]))
    assert_equal({ busy: 0, total: 0 }, Runners::Core::Management.machine_counts(counts[other.id]))
  end

  test "machine_counts is nil for a runner whose type has no adapter" do
    assert_nil Runners::Core::Management.machine_counts(build(:runner, :kubernetes))
  end

  test "not_seen_since holds the runners never seen or last seen before the time" do
    now = Time.current
    never = create(:runner, company: @company, created_by: @user)
    stale = create(:runner, company: @company, created_by: @user, last_seen_at: now - 1.minute)
    at_time = create(:runner, company: @company, created_by: @user, last_seen_at: now)
    create(:runner, company: @company, created_by: @user, last_seen_at: now + 1.minute)

    assert_equal [ never.id, stale.id ].sort, Runner.not_seen_since(now).pluck(:id).sort
    assert_not_includes Runner.not_seen_since(now).pluck(:id), at_time.id
  end

  test "the database accepts a runner with a deleted runner's name" do
    deleted = create(:runner, company: @company, created_by: @user)
    Runners::Core::Registration.delete_runner!(deleted)
    runner = create(:runner, company: @company, created_by: @user)

    assert_nothing_raised { Runner.where(id: runner.id).update_all(name: deleted.name) }
  end

  test "environment_limit is max_environments, or max_concurrency when that is not set" do
    manual = build(:runner, company: @company, created_by: @user, max_concurrency: 3, max_environments: nil)
    limited = build(:runner, company: @company, created_by: @user, max_concurrency: 3, max_environments: 5)

    assert_equal 3, manual.environment_limit
    assert_equal 5, limited.environment_limit
  end

  test "live? is the question of the live scope for one record" do
    runner = create(:runner)

    assert runner.live?
    assert_includes Runner.live, runner
    runner.disable!
    assert_not runner.live?
    assert_not_includes Runner.live, runner
    assert_not create(:runner, deleted_at: Time.current).live?
  end
end

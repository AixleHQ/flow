# frozen_string_literal: true

require "test_helper"

# Runners::Save: the adapter's capabilities, an unavailable type and the
# unique-name race. The config checks are the model's (test/models/runner_test.rb).
class Runners::Core::ManagementSaveTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
  end

  test "a runner is saved with the capabilities its adapter derives" do
    runner = build(:runner, :manual, company: @company, created_by: @user)

    assert Runners::Core::Management.save(runner)
    assert_equal({ "provisionable" => false, "rebuildable" => false }, runner.reload.capabilities)
  end

  test "a config that breaks a type rule is refused with the rule's message, and nothing is saved" do
    runner = build(:runner, :manual, company: @company, created_by: @user, config: {
      "container" => { "extra_mounts" => [ { "source" => "/srv/out", "target" => "/out", "writable" => true } ] }
    })

    assert_not Runners::Core::Management.save(runner)
    assert_equal [ "container.acknowledged_writable_mounts must list /out: it is a writable host mount" ], runner.errors[:config]
    assert_not runner.persisted?
  end

  test "a type without an adapter is refused, with the model's other errors" do
    runner = build(:runner, :kubernetes, company: @company, created_by: @user, name: "")

    assert_not Runners::Core::Management.save(runner)
    assert_includes runner.errors[:runner_type], "is not available yet"
    assert runner.errors.added?(:name, :blank)
    assert_equal 0, Runner.count
  end

  test "execution_mode is set when the runner is created and refused when it changes" do
    runner = create(:runner, :coder, company: @company, created_by: @user)
    runner.config = { "execution_mode" => "host" }

    assert_not Runners::Core::Management.save(runner)
    assert_match(/\Aexecution_mode_locked: /, runner.errors[:config].sole)
    assert_equal({}, runner.reload.config)
  end

  test "a host runner cannot be saved back to container mode, and a save that keeps the mode is allowed" do
    runner = create(:runner, :coder, company: @company, created_by: @user, config: { "execution_mode" => "host" })
    runner.config = { "execution_mode" => "container" }

    assert_not Runners::Core::Management.save(runner)
    assert runner.errors[:config].sole.start_with?("execution_mode_locked")

    runner.config = { "execution_mode" => "host", "host" => { "agent_sudo" => true } }
    assert Runners::Core::Management.save(runner)
    assert_equal true, runner.reload.config.dig("host", "agent_sudo")
  end

  test "writing the default execution_mode of a runner made before the key is no change" do
    runner = create(:runner, :coder, company: @company, created_by: @user)
    runner.config = { "execution_mode" => "container" }

    assert Runners::Core::Management.save(runner)
  end

  test "a name taken by a concurrent save is an error on name" do
    runner = build(:runner, :manual, company: @company, created_by: @user)
    runner.stubs(:save).raises(ActiveRecord::RecordNotUnique)

    assert_not Runners::Core::Management.save(runner)
    assert runner.errors.added?(:name, :taken)
  end
end

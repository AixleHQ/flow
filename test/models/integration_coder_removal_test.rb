# frozen_string_literal: true

require "test_helper"

# Removing a Coder integration that runners used (docs/design/agent-runtimes/runner-coder.md §12).
class IntegrationCoderRemovalTest < ActiveSupport::TestCase
  setup do
    resolve_hosts_publicly!
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
    @runner = create(:runner, :coder, company: @company, created_by: @user, integration: @integration, name: "Cloud")
  end

  test "it is refused while a runner that is not deleted uses it" do
    assert_not @integration.destroy
    assert Integration.exists?(@integration.id)
  end

  test "the refusal names the runners that use it" do
    create(:runner, :coder, company: @company, created_by: @user, integration: @integration, name: "Edge")
    create(:runner, :coder, company: @company, created_by: @user, integration: @integration, name: "Gone", deleted_at: Time.current)

    assert_not @integration.destroy
    assert_match(/\ARunners "Cloud" and "Edge" use this integration\. Delete them first/, @integration.errors.full_messages.to_sentence)

    Runner.find_by!(name: "Edge").update!(deleted_at: Time.current)
    integration = Integration.find(@integration.id)
    assert_not integration.destroy
    assert_match(/\ARunner "Cloud" uses this integration\. Delete it first/, integration.errors.full_messages.to_sentence)
  end

  test "once its runner is deleted and the environment is gone, it is removed and the deleted runner keeps its row without it" do
    coder = FakeCoder.new(@integration)
    coder.add("pool-1")
    environment = create(:runner_environment, :allocated, runner: @runner, external_id: "pool-1")
    holder = Coder::Holder.environment(environment.id)
    locks = Coder::Infrastructure::LockService.new(@integration)
    locks.acquire(workspace_name: "pool-1", workspace_id: "id-pool-1", holder: holder)
    Runners::Interface.delete_runner!(@runner)
    assert_not @integration.reload.destroy, "the environment is being torn down through the integration"
    assert_match(/"Cloud" still has environments/, @integration.errors.full_messages.to_sentence)

    environment.reload.update_columns(state: "gone")
    locks.release_owned(workspace_name: "pool-1", holder: holder)

    assert @integration.reload.destroy
    assert_nil @runner.reload.integration_id
    assert_not_nil @runner.deleted_at
  end

  test "a gone environment that still has a hold keeps the integration until the hold is released" do
    coder = FakeCoder.new(@integration)
    coder.add("pool-1")
    environment = create(:runner_environment, :allocated, runner: @runner, external_id: "pool-1", state: "gone")
    holder = Coder::Holder.environment(environment.id)
    locks = Coder::Infrastructure::LockService.new(@integration)
    locks.acquire(workspace_name: "pool-1", workspace_id: "id-pool-1", holder: holder)
    Runners::Interface.delete_runner!(@runner)

    assert_not @integration.reload.destroy
    assert_match(/"Cloud" still has environments/, @integration.errors.full_messages.to_sentence)
    assert Integration.exists?(@integration.id)

    locks.release_owned(workspace_name: "pool-1", holder: holder)

    assert @integration.reload.destroy
    assert_nil @runner.reload.integration_id
  end

  test "a hold of another integration's environment does not keep this one" do
    other = create(:integration, :coder, :active, company: @company, connected_by: @user, name: "Other")
    other_runner = create(:runner, :coder, company: @company, created_by: @user, integration: other, name: "Elsewhere")
    environment = create(:runner_environment, :allocated, runner: other_runner, external_id: "pool-9", state: "gone")
    Coder::Infrastructure::LockService.new(other)
                                      .acquire(workspace_name: "pool-9", workspace_id: "id-pool-9", holder: Coder::Holder.environment(environment.id))
    Runners::Interface.delete_runner!(@runner)

    assert @integration.reload.destroy
  end

  test "a deleted runner can have its integration cleared and a live one cannot" do
    assert_raises(ArgumentError) { @runner.release_integration! }

    Runners::Interface.delete_runner!(@runner)
    @runner.reload.release_integration!

    assert_nil @runner.reload.integration_id
    assert_not @runner.update(integration: @integration), "it cannot be set again"
  end

  test "a deleted runner with no environment does not keep the integration" do
    Runners::Interface.delete_runner!(@runner)

    assert @integration.reload.destroy
    assert_nil @runner.reload.integration_id
  end

  test "a runner that is not deleted still needs an integration, and a deleted one does not" do
    assert_raises(ActiveRecord::StatementInvalid) do
      Runner.transaction(requires_new: true) { @runner.update_columns(integration_id: nil) }
    end
    @runner.update_columns(deleted_at: Time.current)

    assert_nothing_raised { @runner.update_columns(integration_id: nil) }
  end
end

# frozen_string_literal: true

require "test_helper"

module Coder
  # The wrappers of `Coder::Core::Allocator` over the lock service, which the
  # tools, the cleanup service and the sweep call instead of the infrastructure.
  class AllocatorLocksTest < ActiveSupport::TestCase
    setup do
      @company     = create(:company)
      @user        = create(:user, :admin, company: @company)
      @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
      @locks       = Coder::Infrastructure::LockService.new(@integration)
    end

    def allocator(holder) = Coder::Core::Allocator.new(integration: @integration, holder: holder)

    test "release drops the holder's own hold" do
      holder = Coder::Holder.session(1)
      @locks.acquire(workspace_name: "ws-1", workspace_id: "u1", holder: holder)

      assert allocator(holder).release(workspace_name: "ws-1")
      assert_not @locks.held?(workspace_name: "ws-1")
    end

    test "release leaves another holder's hold alone" do
      @locks.acquire(workspace_name: "ws-1", workspace_id: "u1", holder: Coder::Holder.session(1))

      assert_not allocator(Coder::Holder.session(2)).release(workspace_name: "ws-1")
      assert @locks.held?(workspace_name: "ws-1")
    end

    test "release ends an environment holder's hold" do
      holder = Coder::Holder.environment(5)
      @locks.acquire(workspace_name: "ws-env", workspace_id: "u2", holder: holder)

      assert allocator(holder).release(workspace_name: "ws-env")
      assert_not @locks.held?(workspace_name: "ws-env")
    end

    test "release_all_for_session releases a session's holds and keeps an environment's" do
      project = create(:project, company: @company, owner: @user)
      @locks.acquire(workspace_name: "ws-1", workspace_id: "u1", holder: Coder::Holder.session(7))
      @locks.acquire(workspace_name: "ws-env", workspace_id: "u2", holder: Coder::Holder.environment(7))

      Coder::Core::Allocator.release_all_for_session(OpenStruct.new(id: 7, project: project))

      assert_not @locks.held?(workspace_name: "ws-1")
      assert @locks.held?(workspace_name: "ws-env")
    end

    test "sweep_expired_locks! deletes expired session locks and never an explicit hold" do
      @locks.acquire(workspace_name: "ws-old", workspace_id: "u1", holder: Coder::Holder.session(1))
      @locks.acquire(workspace_name: "ws-live", workspace_id: "u2", holder: Coder::Holder.session(2))
      @locks.acquire(workspace_name: "ws-env", workspace_id: "u3", holder: Coder::Holder.environment(3))
      @integration.integration_data.find_by!(key: "coder:workspace_lock:ws-old").update!(expires_at: 1.minute.ago)

      assert_equal 1, Coder::Core::Allocator.sweep_expired_locks!

      assert_not @integration.integration_data.exists?(key: "coder:workspace_lock:ws-old")
      assert @integration.integration_data.exists?(key: "coder:workspace_lock:ws-live")
      assert @integration.integration_data.exists?(key: "coder:workspace_lock:ws-env")
    end
  end
end

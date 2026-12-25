# frozen_string_literal: true

require "test_helper"

module ProjectTeams
  class PickerTest < ActiveSupport::TestCase
    # Stands in for a runtime adapter: the vendor call is contract-tested with each
    # adapter; here only the reading each credential reports matters.
    class UsageAdapter
      def initialize(utilization_by_token)
        @utilization_by_token = utilization_by_token
      end

      def fetch_subscription_usage(config)
        utilization = @utilization_by_token[config["api_key"]]
        return { status: "unavailable" } if utilization.nil?

        { status: "ok", windows: [ { key: "kiro_credits", utilization: utilization, resets_at: nil } ] }
      end
    end

    setup do
      @owner = create(:user, :with_company)
      @company = @owner.companies.first
      @project = create(:project, company: @company, owner: @owner)
      @workflow = create(:workflow, scope: @project)
      create(:step, workflow: @workflow)
      @team = create(:project_team, project: @project, name: "Planner")
      @anna, @pavel, @olga = %w[Anna Pavel Olga].map { |name| member(name) }
    end

    def member(name, runtime: "kiro_cli", token: name.downcase)
      user = create(:user, company: @company, name: name)
      @project.add_collaborator(user)
      create(:agent_credential, user: user, company: @company, agent_type: runtime, config_data: { "api_key" => token })
      create(:project_team_member, project_team: @team, user: user, position: @team.memberships.count)
      user
    end

    def pick(**options)
      Picker.call(team: @team.reload, workflow: @workflow, **options)
    end

    test "priority gives every run to the first member who can take it" do
      3.times { assert_equal @anna, pick.user }
      assert_nil @team.reload.last_picked_user_id
    end

    test "no strategy gives a run to a paused member until they are resumed" do
      membership = @team.memberships.find_by!(user: @anna)
      membership.update!(paused_at: Time.current)
      usage = Agents::SubscriptionUsageService.new(adapter_resolver: ->(_type) { UsageAdapter.new({ "anna" => 0.0 }) })

      ProjectTeam::STRATEGIES.each do |strategy|
        @team.update!(strategy: strategy)
        picked = Array.new(3) { pick(usage: usage).user }
        assert_not_includes picked, @anna, strategy
      end
      assert_equal "is paused in this team", pick(usage: usage).skipped.sole.reason

      membership.update!(paused_at: nil)
      @team.update!(strategy: "priority")
      assert_equal @anna, pick.user
    end

    test "a team whose members are all paused has nobody to take the run" do
      @team.memberships.update_all(paused_at: Time.current)

      result = pick
      assert_not result.picked?
      assert_match(/Anna: is paused in this team/, result.message)
    end

    test "passes over a member whose credential is out of quota until the hold ends" do
      credential = AgentCredential.find_by!(user: @anna)
      credential.update_column(:quota_exhausted_until, 2.hours.from_now)

      result = pick
      assert_equal @pavel, result.user
      assert_match(/Kiro CLI quota exhausted until/, result.skipped.sole.reason)

      travel 3.hours do
        assert_equal @anna, pick.user
      end
    end

    test "passes over a member whose login can no longer be renewed, and says so" do
      AgentCredential.find_by!(user: @anna).update!(status: :error)

      result = pick
      assert_equal @pavel, result.user
      skip = result.skipped.sole
      assert_equal "Kiro CLI login expired — sign in again in Profile settings", skip.reason
      assert skip.signed_out
      assert_nil skip.held_until
    end

    # Expired, and a live session holds the tokens, so a launch could not refresh
    # them: the same login SessionService's preflight refuses.
    test "passes over a member whose expired login a launch could not refresh" do
      anna = AgentCredential.find_by!(user: @anna)
      anna.update!(agent_type: "claude_code", config_data: { "claudeAiOauth" => {
                     "accessToken" => "sk-ant-tok", "expiresAt" => (1.minute.ago.to_f * 1000).to_i } })
      create(:terminal_session, user: @anna, company_id: @company.id, agent_type: "claude_code", state: "ready")

      result = pick
      assert_equal @pavel, result.user
      assert_equal "Claude Code login expired — sign in again in Profile settings", result.skipped.sole.reason
    end

    test "a member whose first runtime is on hold takes the run on the next one in their order" do
      AgentCredential.find_by!(user: @anna).update_column(:quota_exhausted_until, 2.hours.from_now)
      create(:agent_credential, user: @anna, company: @company, agent_type: "cursor_cli")

      assert_equal @anna, pick.user
      preview = Picker.preview(@team.reload)
      assert_equal @anna, preview.next_user
      assert_equal "cursor_cli", preview.next_runtime
    end

    test "a run that pins no runtime goes to the first runtime in the member's own order" do
      create(:agent_credential, user: @anna, company: @company, agent_type: "cursor_cli")
      assert_equal "kiro_cli", Picker.preview(@team.reload).next_runtime

      CompanyMembership.find_by!(user: @anna, company: @company).update!(runtime_order: %w[cursor_cli kiro_cli])

      assert_equal "cursor_cli", Picker.preview(@team.reload).next_runtime
    end

    test "a run started on a chosen runtime is not moved to another runtime of the member" do
      AgentCredential.find_by!(user: @anna).update_column(:quota_exhausted_until, 2.hours.from_now)
      create(:agent_credential, user: @anna, company: @company, agent_type: "cursor_cli")

      result = pick(agent_runtime: "kiro_cli")

      assert_equal @pavel, result.user
      assert_match(/Kiro CLI quota exhausted until/, result.skipped.sole.reason)
    end

    test "a step pinned to a runtime is not moved to another runtime of the member" do
      @workflow.steps.sole.update!(required_agent_runtime: "kiro_cli")
      AgentCredential.find_by!(user: @anna).update_column(:quota_exhausted_until, 2.hours.from_now)
      create(:agent_credential, user: @anna, company: @company, agent_type: "cursor_cli")

      assert_equal @pavel, pick.user
    end

    test "a member needs a credential for every runtime the steps pin" do
      create(:step, workflow: @workflow, required_agent_runtime: "codex")
      create(:agent_credential, user: @olga, company: @company, agent_type: "codex")

      result = pick
      assert_equal @olga, result.user
      assert_equal [ "has no Codex connected" ] * 2, result.skipped.map(&:reason)
    end

    # Losing access normally takes a member out of the team (Management.prune!);
    # the picker still has to refuse anyone left behind by a write that skipped it.
    test "skips viewers, people who left the project and people without an agent" do
      CompanyMembership.find_by!(user: @anna, company: @company).update_column(:role, "viewer")
      ProjectCollaborator.where(project: @project, user: @pavel).delete_all
      AgentCredential.where(user: @olga).delete_all

      result = pick
      assert_not result.picked?
      assert_equal "No member of team \"Planner\" can take this run — Anna: is a viewer, and viewers can't start runs; " \
                   "Pavel: no longer has access to the project; Olga: has no agent connected in this company.",
                   result.message
    end

    test "the queries a pick costs do not grow with the team" do
      queries = lambda do
        count = 0
        counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { Picker.preview(@team.reload) }
        count
      end
      small = queries.call

      %w[Ivan Maria Petr].each { |name| member(name) }

      assert_equal small, queries.call
    end

    test "round robin hands runs out in turn and remembers whose turn it is" do
      @team.update!(strategy: "round_robin")

      assert_equal [ @anna, @pavel, @olga, @anna ], Array.new(4) { pick.user }
      assert_equal @anna.id, @team.reload.last_picked_user_id
    end

    test "round robin skips a member who cannot take the run without losing their place" do
      @team.update!(strategy: "round_robin")
      AgentCredential.find_by!(user: @pavel).update_column(:quota_exhausted_until, 1.hour.from_now)

      assert_equal [ @anna, @olga, @anna ], Array.new(3) { pick.user }
    end

    test "a preview says who is next and why the others are passed over, without moving the cursor" do
      @team.update!(strategy: "round_robin")
      AgentCredential.find_by!(user: @anna).update_column(:quota_exhausted_until, 2.hours.from_now)

      preview = Picker.preview(@team.reload)

      assert_equal @pavel, preview.next_user
      assert_equal [ @anna ], preview.skipped.map(&:user)
      assert_in_delta 2.hours.from_now, preview.skipped.sole.held_until, 1.second
      assert_nil @team.reload.last_picked_user_id
    end

    test "a member already running a session on the run's runtime is passed over while another is free" do
      create(:terminal_session, :running, user: @anna, project: @project, agent_type: "kiro_cli")

      assert_equal @pavel, pick.user

      create(:terminal_session, :running, user: @pavel, project: @project, agent_type: "kiro_cli")
      create(:terminal_session, :running, user: @olga, project: @project, agent_type: "kiro_cli")
      assert_equal @anna, pick.user, "with everyone busy, the strategy's own pick still takes it"
    end

    test "a quota retry passes over the member it is moving away from" do
      assert_equal @pavel, pick(exclude_user_ids: [ @anna.id ]).user
    end

    test "most remaining picks the member with the most quota left, and falls back to turns without readings" do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      @team.update!(strategy: "most_remaining")
      adapter = UsageAdapter.new("anna" => 90.0, "pavel" => 20.0, "olga" => 55.0)
      usage = Agents::SubscriptionUsageService.new(adapter_resolver: ->(_type) { adapter })
      [ @anna, @pavel, @olga ].each { |user| usage.usage_for(AgentCredential.find_by!(user: user)) }

      assert_equal @pavel, pick(usage: usage).user

      blind = Agents::SubscriptionUsageService.new(adapter_resolver: ->(_type) { UsageAdapter.new({}) })
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      assert_equal @olga, pick(usage: blind).user
    end
  end
end

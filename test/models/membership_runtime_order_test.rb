# frozen_string_literal: true

require "test_helper"

# A member's runtime order is a property of the MEMBERSHIP: the same person has a
# separate, separately-billed credential per company, so "the order my agents run
# in" only means anything inside one company (docs/design/runtime-order.md).
class MembershipRuntimeOrderTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @membership = @user.company_memberships.sole
  end

  test "default_agent_runtime is the first runtime in the member's order" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    @membership.reload.update!(runtime_order: %w[cursor_cli claude_code])

    assert_equal "cursor_cli", @membership.reload.default_agent_runtime
    assert_equal %w[cursor_cli claude_code], @membership.configured_agents
  end

  test "default_agent_runtime is nil when the member has connected nothing" do
    assert_nil @membership.default_agent_runtime
  end

  test "a runtime that cannot start is passed over for the next in order" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                              quota_exhausted_until: 2.hours.from_now)
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli", status: :error)
    create(:agent_credential, user: @user, company: @company, agent_type: "codex")

    assert_equal %w[claude_code cursor_cli codex], @membership.reload.runtime_order
    assert_equal "codex", @membership.default_agent_runtime
  end

  test "when no runtime can start, the first in order still answers, so its launch says what is wrong" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                              quota_exhausted_until: 2.hours.from_now)
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli", status: :error)

    assert_equal "claude_code", @membership.reload.default_agent_runtime
  end

  test "a runtime missing from the order comes after the listed ones, newest first" do
    travel_to(2.days.ago) { create(:agent_credential, user: @user, company: @company, agent_type: "codex") }
    travel_to(1.day.ago) { create(:agent_credential, user: @user, company: @company, agent_type: "gemini_cli") }
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @membership.reload.update!(runtime_order: %w[claude_code])

    assert_equal %w[claude_code gemini_cli codex], @membership.reload.configured_agents
  end

  test "move_runtime_to_front puts one runtime first and keeps the rest in order" do
    @membership.runtime_order = %w[claude_code cursor_cli codex]

    @membership.move_runtime_to_front("codex")

    assert_equal %w[codex claude_code cursor_cli], @membership.runtime_order
  end

  test "the order may name only known runtimes, each once" do
    @membership.runtime_order = %w[claude_code made_up claude_code]

    assert_not @membership.valid?
    assert_includes @membership.errors[:runtime_order], "contains unknown runtimes: made_up"
    assert_includes @membership.errors[:runtime_order], "lists a runtime twice"
  end

  test "each company keeps its own order" do
    other_company = create(:company)
    other_membership = create(:company_membership, user: @user, company: other_company)
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    create(:agent_credential, user: @user, company: other_company, agent_type: "gemini_cli")

    assert_equal %w[claude_code], @membership.reload.runtime_order
    assert_equal %w[gemini_cli], other_membership.reload.runtime_order
  end

  test "a credential from ANOTHER company cannot be the default credential here" do
    other_company = create(:company)
    create(:company_membership, user: @user, company: other_company)
    foreign = create(:agent_credential, user: @user, company: other_company, agent_type: "claude_code")

    @membership.default_agent_credential_id = foreign.id

    assert_not @membership.valid?
    assert_includes @membership.errors[:default_agent_credential_id],
                    "must be a credential of this member in this company"
  end
end

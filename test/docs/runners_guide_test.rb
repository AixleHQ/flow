# frozen_string_literal: true

require "test_helper"

# The user guide for runners exists twice: `docs/user-guide/runners.md` and its portal copy
# `app/frontend/pages/Docs/data/pages/runners.md`. What runner-coder.md §12 lists for the `coder`
# type has to be in both, and the copies must not drift in that section.
class RunnersGuideTest < ActiveSupport::TestCase
  GUIDES = %w[docs/user-guide/runners.md app/frontend/pages/Docs/data/pages/runners.md].freeze

  CODER_CLAIMS = {
    "machines come from the integration" => "workspaces of a Coder integration",
    "a fresh runner deletes free workspaces of a shared pool" => "A fresh runner takes free workspaces of the pool and deletes them",
    "fresh means nothing is seen of earlier sessions" => "sees nothing of earlier runner sessions",
    "the machines are virtual machines" => "**A virtual machine**",
    "root or passwordless sudo" => "Root or passwordless `sudo`",
    "systemd and Docker" => "**systemd**, and **Docker**",
    "the template's autostop stays on and the platform keeps a busy workspace up" => "Keep the template's autostop on, or turn it off",
    "when workspaces are deleted" => "when you Revoke an environment or the runner, and when you delete the runner",
    "keeping the integrations apart is the customer's job" => "is your job",
    "the three policies" => "### The three policies",
    "reset is the default" => "**Reset** (default)",
    "reset is not a wipe of the machine" => "Reset is not a wipe of the virtual machine",
    "a warm workspace costs until it is deleted" => "keeps running and costs until it is deleted",
    "warm reuse needs autostop off or longer than the gap between sessions" => "longer than the gap between sessions",
    "a stopped workspace is retired, not started" => "a workspace that Coder stopped is not started again",
    "an own integration for a warm runner" => "Give a Reset or Reuse runner an integration of its own",
    "a changed policy deletes idle workspaces" => "deletes the runner's idle workspaces",
    "Disable leaves idle workspaces running" => "Disable leaves idle workspaces running",
    "lowering max environments is prospective" => "limits new environments only",
    "Revoke renews a machine" => "Revoke is how you renew a machine",
    "reuse shows earlier sessions to later ones" => "Reuse shows earlier sessions to later ones",
    "the egress" => "### Egress",
    "what host mode is" => "the agent's CLI runs on the workspace's own machine",
    "the mode is read-only after creation" => "switching it needs a new runner",
    "the template's preflight" => "(the `facts.host` block of its check-in)",
    "a failed preflight deletes the workspace" => "A workspace that fails a check fails its environment with the reason",
    "the agent is root-equivalent" => "The agent is root-equivalent on the machine",
    "a credential can be taken under reuse and reset" => "Under Reuse and Reset the agent can take the runner's credential",
    "a bare docker run survives" => "Objects made by a bare `docker run`",
    "sudo changes survive" => "So do changes made through `sudo`",
    "fresh is the guarantee" => "**Fresh is the guarantee.**",
    "agent sudo changes are cleaned only by fresh" => "Changes made through it are cleaned only by Fresh",
    "sudo lacks some capabilities" => "`NET_ADMIN` and `SYS_MODULE`",
    "the IDE's language servers" => "they see the support container's toolchain, not the template's"
  }.freeze

  GUIDES.each do |guide|
    test "#{guide} describes the coder runner" do
      text = Rails.root.join(guide).read.gsub(/\s+/, " ")

      missing = CODER_CLAIMS.reject { |_claim, phrase| text.include?(phrase) }.keys
      assert_empty missing, "#{guide} does not say: #{missing.join('; ')}"
    end
  end

  test "the coder section is the same in both copies" do
    sections = GUIDES.map do |guide|
      text = Rails.root.join(guide).read
      text[/^## Coder runners$.*?(?=^## Adding a machine$)/m]
    end

    assert_not_nil sections.first
    assert_equal sections.first, sections.second
  end
end

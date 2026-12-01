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
    "autostop must be off or longer than a session" => "Autostop off, or longer than a session",
    "when workspaces are deleted" => "when you Revoke an environment or the runner, and when you delete the runner",
    "keeping the integrations apart is the customer's job" => "is your job",
    "the egress" => "### Egress"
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

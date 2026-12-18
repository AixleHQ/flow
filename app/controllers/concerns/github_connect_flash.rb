# frozen_string_literal: true

# What the Integrations page says after a GitHub App installation was
# connected, from GitHub's setup redirect or from the installation picker.
module GithubConnectFlash
  private

  def github_connect_flash(integration)
    return { notice: "GitHub connected" } if integration.persisted? && integration.active?

    { alert: integration.errors.full_messages.to_sentence.presence ||
             integration.settings&.dig("error") || "GitHub connection failed — check integration status" }
  end
end

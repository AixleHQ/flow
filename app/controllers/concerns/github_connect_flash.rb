# frozen_string_literal: true

# What the Integrations page says after a GitHub App installation was
# connected, from GitHub's setup redirect or from the installation picker.
module GithubConnectFlash
  private

  def github_connect_flash(integration)
    if integration.persisted? && integration.active?
      return { notice: "GitHub connected. It still covers the repositories it did before, including ones you cannot push to" } if integration.github_scope_kept

      return { notice: "GitHub connected" }
    end

    { alert: integration.errors.full_messages.to_sentence.presence ||
             integration.settings&.dig("error") || "GitHub connection failed — check integration status" }
  end
end

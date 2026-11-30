# frozen_string_literal: true

module Repositories
  # Refuses a GitHub repository its connection cannot clone when it is added, rather than
  # when the first session fails on it. Listing a repository proves nothing: a fine-grained
  # token with only Metadata lists it, and so does a classic token in an organization that
  # forbids classic tokens; git still answers 403 to both.
  module CloneAccess
    module_function

    # nil when the repository can be cloned, or when GitHub could not be asked: an
    # outage must not stop a repository from being added.
    def refusal(integration, full_name)
      return nil unless integration&.github? && full_name.present?

      reason = RepositoryService.for(integration).contents_refusal(full_name)
      return nil unless reason

      "The GitHub connection #{integration.name} cannot read #{full_name}, so sessions cannot clone it. " \
        "GitHub answered: \"#{reason.delete_suffix('.')}\". " \
        "The connection needs Contents: Read on this repository (Read and write for agents that push)."
    rescue StandardError => e
      Rails.logger.warn("[Repositories::CloneAccess] could not check #{full_name}: #{e.class}")
      nil
    end
  end
end

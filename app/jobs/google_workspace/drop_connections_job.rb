# frozen_string_literal: true

module GoogleWorkspace
  # A membership that ends takes the person's Google connections on that company's client
  # with it (docs/design/google-personal-connections.md §7). A job, because revoking calls
  # Google; the tool's membership check refuses the token meanwhile.
  class DropConnectionsJob < ApplicationJob
    queue_as :default

    def perform(user_id, company_id)
      UserConnection.drop_for_membership!(user_id: user_id, company_id: company_id)
    end
  end
end

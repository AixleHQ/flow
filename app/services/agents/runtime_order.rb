# frozen_string_literal: true

module Agents
  # The order one member's runtimes are tried in for a workflow step that pins none
  # (docs/design/runtime-order.md): the order they set on their profile, then any
  # runtime missing from it, newest first.
  module RuntimeOrder
    module_function

    # @param credentials [Array<AgentCredential>] one member's credentials in one company
    # @param order [Array<String>] CompanyMembership#runtime_order
    def sort(credentials, order)
      position = order.each_with_index.to_h
      newest_first = credentials.sort_by { |credential| [ -credential.created_at.to_f, -credential.id.to_i ] }
      newest_first.each_with_index
                  .sort_by { |credential, index| [ position.fetch(credential.agent_type, order.size), index ] }
                  .map(&:first)
    end

    # The first credential a session could start on now. When none can, the first
    # in order: its launch then says what is wrong with it, as it did before there
    # was an order.
    def pick(credentials, order)
      sorted = sort(credentials, order)
      sorted.find(&:launchable?) || sorted.first
    end

    def runtime_for(user_id:, company_id:)
      return nil if user_id.blank? || company_id.blank?

      order = CompanyMembership.where(user_id: user_id, company_id: company_id).pick(:runtime_order) || []
      pick(AgentCredential.where(user_id: user_id, company_id: company_id).to_a, order)&.agent_type
    end
  end
end

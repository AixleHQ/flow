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

    # The first credential a session could start on now, leaving out the runtimes in
    # `except` (WorkflowRun#runtimes_stopped_on) unless that leaves none. When none
    # can start, the first in order: its launch then says what is wrong with it, as
    # it did before there was an order.
    def pick(credentials, order, except: [])
      remaining = credentials.reject { |credential| except.include?(credential.agent_type) }
      sorted = sort(remaining.presence || credentials, order)
      sorted.find(&:launchable?) || sorted.first
    end

    def runtime_for(user_id:, company_id:, except: [])
      credentials, order = member_credentials(user_id, company_id)
      pick(credentials, order, except: except)&.agent_type
    end

    # The runtime a step that stopped on `except` moves to: the first after them in
    # the member's order that can start now, or nil when none is left.
    def next_runtime(user_id:, company_id:, except:)
      credentials, order = member_credentials(user_id, company_id)
      remaining = credentials.reject { |credential| except.include?(credential.agent_type) }
      sort(remaining, order).find(&:launchable?)&.agent_type
    end

    def member_credentials(user_id, company_id)
      return [ [], [] ] if user_id.blank? || company_id.blank?

      order = CompanyMembership.where(user_id: user_id, company_id: company_id).pick(:runtime_order) || []
      [ AgentCredential.where(user_id: user_id, company_id: company_id).to_a, order ]
    end
  end
end

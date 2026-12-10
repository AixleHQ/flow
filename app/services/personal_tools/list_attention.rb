# frozen_string_literal: true

module PersonalTools
  # docs/design/agency-partners.md §6.5: what needs you across every company you are in.
  class ListAttention < Base
    tool do
      display_name "List Attention"
      description "List what needs attention across every company you belong to, newest first: runs that failed " \
                  "in the last week, steps waiting for an answer, steps stopped by a provider quota, agent logins " \
                  "that need a new sign-in, and, for workspaces you administer, a trial running out or a workspace " \
                  "stopped for billing. Each item names its company and the page to open."
      audience :user
      tags :account
      read_only
      returns items: [ { kind: :string, company_id: :integer, company_name: :string, company_slug: :string,
                         title: :string, detail: :string?, at: :string?, path: :string } ]
      param :company_id, type: :integer, description: "Only this company's items (ids from list_companies)."
    end

    def execute
      ids = membership_company_ids
      ids &= [ params[:company_id].to_i ] if params[:company_id].present?
      items = Attention::Feed.new(user, company_ids: ids).to_a
      success(items: items)
    end
  end
end

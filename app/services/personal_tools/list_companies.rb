# frozen_string_literal: true

module PersonalTools
  class ListCompanies < Base
    tool do
      display_name "List Companies"
      description "List the companies your Aixle account actively belongs to, with your role in each and ids to use in other tools."
      audience :user
      tags :account
      read_only
      returns companies: [ "ToolOutputs::CompanyRowResource" ]
      input_schema(type: "object", properties: {}, required: [])
    end

    def execute
      memberships = user.company_memberships.active.where(company_id: membership_company_ids).includes(:company).to_a
      success(companies: ToolOutputs::CompanyRowResource.new(memberships).to_h)
    end
  end
end

# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    class GoogleWorkspacesPolicyTest < ActiveSupport::TestCase
      QUERIES = %i[show? update? destroy? remove_connection?].freeze

      setup do
        @company = create(:company)
      end

      def policy_for(user)
        GoogleWorkspacesPolicy.new(BaseContext.new(user, {}, company: @company), :google_workspaces)
      end

      test "only the company's own admins see and manage its Google client" do
        admin = create(:user, :admin, company: @company)
        employee = create(:user, :employee, company: @company)
        outsider = create(:user, :admin, company: create(:company))

        QUERIES.each do |query|
          assert policy_for(admin).public_send(query), query
          assert_not policy_for(employee).public_send(query), query
          assert_not policy_for(outsider).public_send(query), query
        end
      end
    end
  end
end

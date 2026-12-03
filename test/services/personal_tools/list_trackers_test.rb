# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class ListTrackersTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
    end

    def create_tracker(project, **attributes)
      integration = create(:integration, :azure_devops, :active, company: project.company, project: project)
      create(:project_tracker, integration: integration, project: project, **attributes)
    end

    def list(project)
      JSON.parse(ListTrackers.new(params: { project_id: project.id }, user: @user).execute[:stdout])
    end

    test "lists the project's trackers with their handle, access and status, and nothing secret" do
      tracker = create_tracker(@project, handle: "boards", primary: true)
      create_tracker(create(:project, owner: @user, company: @company))

      rows = list(@project)["trackers"]

      assert_equal [ tracker.id ], rows.pluck("id")
      assert_equal %w[boards azure_devops read_write active], rows.first.values_at("handle", "provider", "access", "status")
      assert rows.first["primary"]
      assert_not_includes rows.first.keys, "integration_id"
    end

    test "a detached tracker is listed with its status" do
      tracker = create_tracker(@project)
      tracker.detach!

      assert_equal [ "detached" ], list(@project)["trackers"].pluck("status")
    end
  end
end

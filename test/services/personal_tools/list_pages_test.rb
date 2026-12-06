# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class ListPagesTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
    end

    def list(project = @project, user: @user)
      JSON.parse(ListPages.new(params: { project_id: project.id }, user: user).execute[:stdout])["pages"]
    end

    test "lists the project's pages with what a workflow's page lists need, and nothing secret" do
      page = create(:page, :published, project: @project, title: "Launch plan", chat_enabled: true)
      create(:page_review, page: page)
      paused = create(:page, :paused, project: @project)
      create(:page)

      rows = list

      assert_equal [ paused.id, page.id ].sort, rows.pluck("id").sort
      row = rows.find { |r| r["id"] == page.id }
      assert_equal [ page.public_id, "Launch plan", "enabled", true, 1, true, true ],
                   row.values_at("public_id", "title", "state", "live", "latest_version", "chat_enabled", "review_open")
      assert_equal false, rows.find { |r| r["id"] == paused.id }["live"] # rubocop:disable Minitest/RefuteFalse
      assert_not_includes rows.to_json, page.password
    end

    test "a project the user cannot reach is not found" do
      assert_raises(Base::NotFoundError) { list(create(:project, :standalone)) }
    end
  end
end

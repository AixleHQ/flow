# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class ListPagesTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
    end

    def queries_during(&)
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
      count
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

    test "the query count does not grow with the number of pages" do
      create(:page_review, page: create(:page, :published, project: @project))
      one = queries_during { list }
      3.times { create(:page_review, page: create(:page, :published, project: @project)) }

      assert_equal one, queries_during { list }
    end

    test "a project the user cannot reach is not found" do
      assert_raises(Base::NotFoundError) { list(create(:project, :standalone)) }
    end
  end
end

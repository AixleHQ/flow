# frozen_string_literal: true

require "test_helper"

class TrackerPickerResourceTest < ActiveSupport::TestCase
  setup do
    @hosting = create(:integration, :azure_devops, :active)
    @project = @hosting.project
    @tracker = create(:project_tracker, integration: @hosting, project: @project, handle: "boards")
    create(:repository, :azure_devops, integration: @hosting, scope: @project)
    @plain = create(:project_tracker, integration: create(:integration, :azure_devops, :active, company: @project.company,
                                                                                               project: @project),
                                      project: @project, handle: "plain")
  end

  def rows
    ProjectTracker.for_project(@project).for_picker.order(:id).map { |t| TrackerPickerResource.new(t).to_h }
  end

  test "a tracker whose connection hosts a repository of the project says so, one that does not says it does not" do
    assert_equal [ [ "boards", true ], [ "plain", false ] ], rows.map { |row| row.values_at("handle", "hostsRepository") }
  end

  test "a repository counts for the project that owns it only" do
    other = create(:project, company: @project.company, owner: @project.owner)
    repository = @tracker.integration.repositories.first
    assert repository.owned_by_project?(@project.id)
    assert_not repository.owned_by_project?(other.id)
  end

  test "carries whether a mention of Aixle is recognized" do
    assert_equal [ false, false ], rows.pluck("mentionsRecognized")
  end

  test "the queries do not grow with the number of trackers" do
    one = count_queries { rows }
    create(:project_tracker, integration: create(:integration, :azure_devops, :active, company: @project.company,
                                                                                       project: @project),
                             project: @project, handle: "third")
    create(:project_tracker, integration: create(:integration, :azure_devops, :active, company: @project.company,
                                                                                       project: @project),
                             project: @project, handle: "fourth")

    assert_equal one, count_queries { rows }
  end

  private

  def count_queries(&block)
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end
end

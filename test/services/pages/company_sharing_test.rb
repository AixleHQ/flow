# frozen_string_literal: true

require "test_helper"

class Pages::CompanySharingTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone, interactive_pages_enabled: true)
  end

  test "a published page the pages domain serves can be opened, through a signed address of its latest version" do
    page = create(:page, :published, project: @project)
    page.update!(latest_version: 3)

    assert_nil Pages::CompanySharing.unavailable_reason(page)
    assert_match %r{\Ahttps://#{page.public_id}-c\.pages\.test/v/3/\d+\.[\w-]+/index\.html\z}, Pages::CompanySharing.open_url(page)
  end

  test "says why a page cannot be opened" do
    reasons = {
      create(:page, :published, :taken_down, project: @project) => "Taken down",
      create(:page, :published, :off, project: @project) => "Disabled",
      create(:page, :published, :expired, project: @project) => "Expired",
      create(:page, project: @project) => "Not published yet"
    }
    reasons.each { |page, reason| assert_equal reason, Pages::CompanySharing.unavailable_reason(page) }

    paused = create(:page, :published, :paused, project: @project)
    assert_nil Pages::CompanySharing.unavailable_reason(paused), "a paused page is still served"

    @project.update!(interactive_pages_enabled: false)
    assert_equal "Pages are off in its project", Pages::CompanySharing.unavailable_reason(paused.reload)
  end
end

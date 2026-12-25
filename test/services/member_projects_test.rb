# frozen_string_literal: true

require "test_helper"

class MemberProjectsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @member = create(:user, :employee, company: @company)
    @site = create(:project, company: @company, owner: @admin, name: "Site")
    create(:project_collaborator, project: @site, user: @member)
  end

  test "lists each member's projects by name, marking the owner and naming their teams" do
    app = create(:project, company: @company, owner: @member, name: "App")
    %w[Reviewers Planners].each do |name|
      create(:project_team_member, project_team: create(:project_team, project: @site, name: name), user: @member)
    end

    result = MemberProjects.for_company(@company, viewer: @admin)

    assert_equal [ { id: app.id, name: "App", owner: true, teams: [] },
                   { id: @site.id, name: "Site", owner: false, teams: %w[Planners Reviewers] } ], result[@member.id]
    assert_equal [ { id: @site.id, name: "Site", owner: true, teams: [] } ], result[@admin.id]
  end

  test "leaves out projects the viewer cannot open" do
    create(:project, company: @company, owner: @admin, name: "Not theirs")
    create(:project, company: @company, owner: @member, name: "Sandbox", visibility: "private")

    assert_equal [ "Site" ], names_seen_by(@member, of: @admin)
    assert_equal [ "Site" ], names_seen_by(@admin, of: @member)
    assert_equal %w[Sandbox Site], names_seen_by(@member, of: @member)
  end

  test "leaves out archived projects and other companies' projects" do
    create(:project, company: @company, owner: @admin, name: "Old", state: :archived)
    other_company = create(:company)
    create(:company_membership, user: @admin, company: other_company, role: "admin")
    create(:project, company: other_company, owner: @admin, name: "Elsewhere")

    assert_equal [ "Site" ], names_seen_by(@admin, of: @admin)
  end

  private

  def names_seen_by(viewer, of:)
    MemberProjects.for_company(@company, viewer: viewer).fetch(of.id, []).pluck(:name)
  end
end

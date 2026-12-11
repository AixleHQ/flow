# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class UpdateSkillTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @project = create(:project, owner: @user, company: @user.companies.first)
    end

    def execute(skill, content)
      UpdateSkill.new(params: { project_id: @project.id, skill_id: skill.id, content: content }, user: @user).execute
    end

    test "rewrites a hand-written skill from new SKILL.md content" do
      skill = create(:skill, scope: @project, name: "release-notes", origin: :manual, package: nil, source: nil)
      content = "---\nname: release-notes\ntitle: Release Notes\ndescription: Writes release notes.\n---\n\nSummarize.\n"

      result = execute(skill, content)

      assert_equal 0, result[:exit_code]
      assert_equal({ "id" => skill.id, "name" => "release-notes", "title" => "Release Notes" }, JSON.parse(result[:stdout]))
      assert_equal "Writes release notes.", skill.reload.description
    end

    test "refuses a registry skill" do
      skill = create(:skill, scope: @project)

      result = execute(skill, "---\nname: x\ndescription: y\n---\n\nbody\n")

      assert_not_equal 0, result[:exit_code]
      assert_match(/Registry skills cannot be edited/, result[:stderr])
    end
  end
end

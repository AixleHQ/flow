# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    module Projects
      class ReviewsPolicyTest < ActiveSupport::TestCase
        setup do
          @company = create(:company)
          @owner = create(:user, :employee, company: @company)
          @project = create(:project, company: @company, owner: @owner)
        end

        def allowed(user)
          policy = ReviewsPolicy.new(ProjectContext.new(user, {}, project: @project), :reviews)
          %i[index? show? submit? reopen?].select { |query| policy.public_send(query) }
        end

        test "members of the project read and review" do
          collaborator = create(:user, :employee, company: @company).tap { |user| @project.add_collaborator(user) }

          [ @owner, collaborator, create(:user, :admin, company: @company) ].each do |user|
            assert_equal %i[index? show? submit? reopen?], allowed(user)
          end
        end

        test "a viewer reads reviews but does not review" do
          viewer = create(:user, :viewer, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
          @project.add_collaborator(viewer)

          assert_equal %i[index? show?], allowed(viewer)
        end

        test "someone outside the project gets nothing" do
          assert_empty allowed(create(:user, :employee, company: @company))
        end
      end
    end
  end
end

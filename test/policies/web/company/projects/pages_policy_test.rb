# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    module Projects
      class PagesPolicyTest < ActiveSupport::TestCase
        READS = %i[index? show?].freeze
        WRITES = %i[create? create_message? wake? suspend? update? password? chat? reset? renew? destroy?].freeze

        setup do
          @company = create(:company)
          @owner = create(:user, :employee, company: @company)
          @project = create(:project, company: @company, owner: @owner)
        end

        def policy_for(user)
          PagesPolicy.new(ProjectContext.new(user, {}, project: @project), :pages)
        end

        def collaborator_with(*traits, **attrs)
          create(:user, *traits, company: @company, **attrs).tap { |user| @project.add_collaborator(user) }
        end

        def allowed(user)
          policy = policy_for(user)
          (READS + WRITES).select { |query| policy.public_send(query) }
        end

        test "the project's owner, a company admin and a collaborator may do everything, settings and password included" do
          [ @owner, create(:user, :admin, company: @company), collaborator_with(:employee) ].each do |user|
            assert_equal READS + WRITES, allowed(user)
          end
        end

        test "a viewer only watches" do
          viewer = collaborator_with(:viewer, email: "client-#{SecureRandom.hex(3)}@external.com")

          assert_equal READS, allowed(viewer)
        end

        test "someone outside the project gets nothing" do
          assert_empty allowed(create(:user, :employee, company: @company))
          assert_empty allowed(create(:user, :admin, company: create(:company)))
        end
      end
    end
  end
end

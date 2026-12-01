# frozen_string_literal: true

require "test_helper"

module SelfHosted
  class BootstrapTest < ActiveSupport::TestCase
    test "creates a company and an admin who can sign in with a generated password" do
      result = Bootstrap.call(email: " Owner@Example.org ")

      assert result.created
      user = User.find_by!(email: "owner@example.org")
      assert user.authenticate(result.password), "the printed password signs the admin in"
      membership = user.company_memberships.sole
      assert_equal "admin", membership.role
      assert_equal "active", membership.state
      assert_equal "example.org", membership.company.email_domain
      assert_equal false, membership.company.auto_accept_users # rubocop:disable Minitest/RefuteFalse
    end

    test "keeps a given password and does not echo it" do
      result = Bootstrap.call(email: "owner@example.org", password: "a-long-enough-password")

      assert result.created
      assert_nil result.password
      assert User.find_by!(email: "owner@example.org").authenticate("a-long-enough-password")
    end

    test "does nothing once any user exists" do
      create(:user)

      assert_no_difference [ "User.count", "Company.count" ] do
        result = Bootstrap.call(email: "owner@example.org")

        assert_equal false, result.created # rubocop:disable Minitest/RefuteFalse
      end
    end
  end
end

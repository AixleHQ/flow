# frozen_string_literal: true

require "test_helper"

class DeploymentModeTest < ActiveSupport::TestCase
  def with_mode(mode)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: mode))
  end

  def with_stripe_key(key)
    Settings.stubs(:stripe).returns(Hashie::Mash.new(secret_key: key))
  end

  test "an installation that sets nothing is self-hosted" do
    [ nil, "", "  " ].each do |unset|
      with_mode(unset)

      assert_equal Deployment::SELF_HOSTED, Deployment.mode, "DEPLOYMENT_MODE=#{unset.inspect}"
      assert_not Deployment.misconfigured?
    end
  end

  test "a recognised value is read whatever its case" do
    with_mode(" SaaS ")

    assert_equal Deployment::SAAS, Deployment.mode
  end

  # Whoever set it meant something other than the default.
  test "a value nobody recognises reads as the hosted product" do
    with_mode("sass")

    assert_equal Deployment::SAAS, Deployment.mode
    assert Deployment.misconfigured?
  end

  # A hosted installation whose DEPLOYMENT_MODE went missing would run every
  # company unbounded and unbilled. Its Stripe key gives it away, and the boot
  # refuses (config/initializers/required_env.rb).
  test "a Stripe key in a self-hosted installation is refused" do
    with_stripe_key("sk_test")

    with_mode(nil)
    assert Deployment.stripe_without_saas?

    with_mode(Deployment::SAAS)
    assert_not Deployment.stripe_without_saas?
  end

  test "a self-hosted installation without Stripe starts" do
    with_stripe_key(nil)
    with_mode(nil)

    assert_not Deployment.stripe_without_saas?
  end
end

# frozen_string_literal: true

# Agencies exist only where we host (Agencies.enabled?).
module AgenciesHelper
  def enable_agencies!
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
  end

  def disable_agencies!
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SELF_HOSTED))
  end
end

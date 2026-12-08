# frozen_string_literal: true

# Agencies exist only where we host, behind the `agencies` flag (Agencies.enabled?).
module AgenciesHelper
  def enable_agencies!
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    FeatureFlag.find_or_create_by!(key: "agencies").update!(enabled: true)
    Current.feature_snapshot = nil
  end
end

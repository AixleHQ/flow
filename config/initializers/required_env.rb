# frozen_string_literal: true

# Fail fast in every deployed environment (staging included) if critical settings
# are missing. This prevents a misconfigured deploy from serving requests with
# default/empty keys that could silently corrupt encrypted data, or storing uploads
# in a bucket named "fake" (config/settings.yml's fallback).
unless Rails.env.local?
  %w[
    RAILS_SECRET_KEY_BASE
    CREDENTIALS_SECRET_KEY
    CONFIG_ITEMS_SECRET_KEY
    INTEGRATIONS_SECRET_KEY
    OAUTH_SECRET_KEY
    AWS_S3_BUCKET
  ].each do |var|
    raise "Required environment variable #{var} is not set" if ENV[var].blank?
  end

  # Opening self-serve signup without a way to take payment is a trap that only
  # springs later: people sign up, spend the free allowance, and reach a stop
  # with no card to add and no button to press. The two switches must not be
  # able to drift apart, so the deploy refuses rather than the customers finding
  # out.
  #
  # AFTER INITIALIZATION, not here. Both predicates live in app/, and an
  # initializer that names an autoloadable constant raises NameError before
  # Zeitwerk is ready — which broke the image build rather than the deploy it was
  # meant to guard. Asking the same two objects the rest of the application asks
  # is worth the wait; a second copy of the rule in ENV terms would be a second
  # thing to keep in step.
  #
  # Deliberately not inside Deployment.self_serve_signup?: a key that goes
  # missing must fail loudly rather than quietly closing the door on new
  # customers while the ones inside wonder what happened.
  Rails.application.config.after_initialize do
    if Deployment.self_serve_signup? && !Billing::StripeClient.new.configured?
      raise "REGISTRATION_ENABLED is on but Stripe is not configured: set STRIPE_SECRET_KEY and " \
            "STRIPE_PRICE_ID, or close registration. A workspace that signs itself up spends its free " \
            "capacity and then has nowhere to pay."
    end

    if Deployment.stripe_without_saas?
      raise "STRIPE_SECRET_KEY is set but DEPLOYMENT_MODE is self_hosted, which is also what an unset " \
            "DEPLOYMENT_MODE means. A hosted installation sets DEPLOYMENT_MODE=saas; a self-hosted one " \
            "bills nobody and needs no Stripe keys."
    end

    # The callback proxy's ports (Settings.runners.proxy). A bad one fails only
    # later, and only some sessions: a span of 0 divides by zero while a
    # `network: host` session's env is built, a base + span past 65535 gives
    # the host runner a port it refuses, a sidecar on one of the image's ports
    # fights the agent for it. The rules live with the ports, in app/.
    proxy_problem = Runners::Interface.proxy_settings_problems.first
    raise proxy_problem if proxy_problem

    # The interactive tunnel's ports with `network: host` (Settings.runners.tunnel).
    tunnel_problem = Runners::Interface.tunnel_settings_problems.first
    raise tunnel_problem if tunnel_problem
  end
end

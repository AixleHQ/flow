# frozen_string_literal: true

# Secure follows FORCE_SSL in deployed environments. Rails does not set a Secure cookie on an
# http request, so a plain-http self-hosted install would never get a session and every
# sign-in would fail its CSRF check.
secure = !Rails.env.local? && Settings.app.force_ssl
Rails.application.config.session_store(:cookie_store, key: "_aixle_session", same_site: :lax, secure: secure)

# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Define an application-wide content security policy.
# See the Securing Rails Applications Guide for more information:
# https://guides.rubyonrails.org/security.html#content-security-policy-header

# CSP violations are sent to Sentry's Security Header endpoint (derived from the
# frontend DSN, so it follows per-env config and needs no extra secret) where
# they aggregate as issues. Falls back to the local /csp-violation-report-endpoint
# sink when no DSN is configured (e.g. dev/test).
csp_report_uri =
  begin
    dsn = Settings.sentry.frontend_dsn.to_s
    if dsn.present?
      u = URI.parse(dsn)
      "#{u.scheme}://#{u.host}/api/#{u.path.delete_prefix('/')}/security/?sentry_key=#{u.user}"
    else
      "/csp-violation-report-endpoint"
    end
  rescue URI::InvalidURIError
    "/csp-violation-report-endpoint"
  end

# Scripts, stylesheets and fonts come from this origin or the asset host, never from
# "any https URL"; the one inline script the app layout needs carries the per-request nonce.
own_hosts = [ :self, Settings.asset_host.presence ].compact

# Flow's page screen frames a page's canvas from its own origin on the pages
# domain (docs/design/interactive-pages.md §6.6). Pages::Urls#frame_src says the same,
# but app code cannot be autoloaded while initializers run.
pages_frame_src =
  if Settings.pages.domain.present? && Settings.pages.signing_key.present?
    host, port = Settings.pages.domain.to_s.split(":", 2)
    [ "#{Settings.pages.scheme.presence || 'https'}://*.#{host}#{":#{port}" if port}" ]
  else
    []
  end

# Where agent containers answer: the IDE is framed and terminals open a websocket.
# ContainerAddress says the same of one session, but app code cannot be autoloaded
# while initializers run.
module ContainerSources
  module_function

  def for(base, sessions_domain: Settings.traefik.sessions_domain)
    return base if sessions_domain.blank?

    URI.parse(base.to_s).then do |uri|
      "#{uri.scheme}://*.#{sessions_domain}#{":#{uri.port}" unless uri.port == uri.default_port}"
    end
  end
end

# Outside development and test, stored files are served on presigned URLs from
# the S3 bucket's own host (ShrineSetup.s3!): a PDF preview loads in a frame,
# audio and video as media. The SDK signs either the global or the regional name.
module StoredFileSources
  module_function

  def hosts(env: Rails.env, bucket: Settings.aws.bucket, region: Settings.aws.region)
    return [] if env.local? || bucket.blank?

    [ "https://#{bucket}.s3.amazonaws.com", ("https://#{bucket}.s3.#{region}.amazonaws.com" if region.present?) ].compact
  end
end

# An enforced policy of the directives no page can trip over (nothing here uses
# <base> or plugins, or is framed by another site), sent while the full policy is
# still report-only. It runs outside Rails' CSP middleware on purpose: that
# middleware adds nothing to a response that already carries a policy, so this
# one is added on the way out, after it.
class StructuralContentSecurityPolicy
  POLICY = "base-uri 'self'; object-src 'none'; frame-ancestors 'self'"

  def initialize(app)
    @app = app
  end

  def call(env)
    status, headers, body = @app.call(env)
    headers[ActionDispatch::Constants::CONTENT_SECURITY_POLICY] ||= POLICY
    [ status, headers, body ]
  end
end

Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.base_uri    :self
    policy.frame_ancestors :self
    policy.font_src(*own_hosts, :data)
    policy.img_src     :self, :https, :data, :blob
    policy.object_src  :none
    policy.script_src(*own_hosts)
    # Mantine writes style attributes at runtime.
    policy.style_src(*own_hosts, :unsafe_inline)
    # Sentry's session replay compresses in a worker it starts from a blob: URL.
    policy.worker_src  :self, :blob
    policy.connect_src :self, :https, "wss://#{Settings.domain}", ContainerSources.for(Settings.traefik.ws_base)
    # The workspace IDE panel embeds VS Code cross-origin (Traefik host), so
    # frame_src must allow that origin. Terminals are not framed: they open
    # ttyd's websocket from the page. connect_src names it because `https:` does
    # not match wss: by the CSP spec.
    policy.frame_src   :self, ContainerSources.for(Settings.traefik.http_base), *StoredFileSources.hosts, *pages_frame_src
    policy.media_src   :self, *StoredFileSources.hosts
    policy.report_uri  csp_report_uri
    if Rails.env.development?
      policy.script_src(*policy.script_src, :unsafe_eval)
      policy.connect_src(*policy.connect_src, "ws://localhost:*", "http://localhost:*")
      policy.frame_src(*policy.frame_src, "http://localhost:*")
    end
  end

  config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[script-src]

  # The whole policy is enforced once CSP_ENFORCE=true; until then it only reports.
  config.content_security_policy_report_only = !Settings.security.csp_enforce
  config.middleware.insert_before ActionDispatch::ContentSecurityPolicy::Middleware, StructuralContentSecurityPolicy
end

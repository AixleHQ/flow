# frozen_string_literal: true

source "https://rubygems.org"

ruby file: ".ruby-version"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.4"
# Use postgresql as the database for Active Record
gem "pg", "~> 1.7"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"

# Durable ActiveJob backend. Without it Rails falls back to the in-memory async
# adapter, where an enqueued mail is lost on restart — and the invitation mail is
# the only way a person gets into the product.
gem "solid_queue", "~> 1.7"
# Use Tailwind CSS [https://github.com/rails/tailwindcss-rails]
# gem "tailwindcss-rails"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
gem "bcrypt", "~> 3.1.22"

# Authentication
gem "omniauth"
gem "omniauth-google-oauth2"
gem "omniauth-rails_csrf_protection"
# Microsoft work/school accounts. The successor to omniauth-azure-activedirectory-v2;
# multi-tenant by default, and it folds the Entra `tid` into the UID.
gem "omniauth-entra-id", "~> 3.1"
# Only the strategies above need oauth2. 2.0.22–2.0.26 replay a token request's
# body (the authorization code, a refresh token) on a cross-origin redirect
# (GHSA-h4fh-g8xf-8255); 2.1.0 refuses the redirect. Without this floor a
# conservative resolve walks oauth2 back to 2.0.10.
gem "oauth2", ">= 2.1.0"
# Generic per-company OIDC connections. NOT an OmniAuth strategy: a customer's
# issuer and client credentials are a database row, and OmniAuth strategies are
# boot-time initializer constants (AD-4).
gem "openid_connect", "~> 2.5"
# Passkeys. Owns the WebAuthn ceremonies and attestation verification; this app
# still owns credential storage, the UI and account recovery.
gem "webauthn", "~> 3.5"
# SCIM 2.0 as a service provider: a customer's directory pushes joiners and
# leavers to us. The filter-query grammar is genuinely hard ABNF work, which is
# what justifies the dependency over hand-rolling.
gem "scimitar", "~> 2.15"

gem "aasm"

gem "administrate"
gem "administrate-field-shrine"
gem "administrate-field-jsonb"
# Asset pipeline for the Administrate admin UI. Administrate <1.0 pulled in
# sprockets-rails transitively; 1.0 dropped that and ships precompiled assets,
# so we now declare a pipeline directly (Propshaft serves the gem's prebuilt
# CSS/JS without a compile step). See administrate docs/migrating-to-v1.md.
gem "propshaft"
# Renders the Markdown an agent writes in an email reply.
gem "commonmarker"
gem "config"
gem "enumerize"
gem "gitlab"
gem "haml-rails"
gem "hashie"
gem "jwt"
gem "octokit"
gem "ts_routes"
gem "pundit"
gem "pagy"
gem "rack-attack"
gem "rack-cors"
gem "ransack"

gem "sentry-ruby"
gem "sentry-rails"

gem "rails-i18n"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
# gem "tzinfo-data", platforms: %i[ windows jruby ]

# Action Cable's Redis adapter asks for redis >= 4, < 7 when it loads, and only
# deployed environments load it: the test env's cable adapter is `test`, so CI
# never exercises cable pub/sub. test/config/action_cable_redis_test.rb loads
# the adapter to catch a redis version it rejects.
gem "redis", ">= 4", "< 7"

# Temporal workflow orchestration (official SDK)
gem "temporalio"

# Held below json 3.0, whose `JSON.parse` takes its options as keywords only and
# rejects `create_additions`, an option json 3 removed. temporalio's payload
# converter passes them positionally (`JSON.parse(payload.data, @parse_options)`
# in converters/payload_converter/json_plain.rb), so under json 3 every payload
# decode raises ArgumentError and every workflow task fails — the worker retries
# them forever rather than erroring out, which reads as a hang, not a failure.
# Present in temporalio 1.7 through 1.13. The SDK's default options are
# `{ create_additions: true }`; TemporalService.data_converter already passes none,
# so the pin can go once the SDK switches to keywords.
gem "json", "< 3"

# The Ruby image's default psych is older. The floor covers GHSA-cc8r-2g8f-7gh9
# and GHSA-g66p-mmhj-j648: CPU/memory blow-up and a leak in YAML.safe_load, which
# Skills::SkillMarkdown runs on user-supplied frontmatter.
gem "psych", ">= 5.5.4"

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false
gem "csv" # Required for CSV parsing

# Deploy this application anywhere as a Docker container [https://kamal-deploy.org]
# gem "kamal", require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma [https://github.com/basecamp/thruster/]
gem "thruster", require: false
gem "vite_rails", "~> 3.11"
gem "oas_rails"

# Inertia.js - modern monolith (server-side routing + React components)
gem "inertia_rails"
gem "inertia_cable"

# Alba - fast serializer with Typelizer support
gem "alba"

# Typelizer - auto-generate TypeScript interfaces from Alba resources
gem "typelizer"

# gem "image_processing", "~> 1.2"

# JSON Schema 2020-12 meta-validation of tenant-authored tool schemas
# (Tool#custom_definition_hygiene). Also an mcp-gem dependency.
gem "json_schemer"

# MCP (Model Context Protocol) server — official Ruby SDK. A stateless
# MCP::Server is built per request from the authenticated TerminalSession
# (McpController + Tools::McpRequestHandler).
gem "mcp"

# Only for PostHog::MCP, the MCP analytics of the personal MCP server
# (Analytics::MCPCalls). Events still leave through Analytics::CaptureJob, not its client.
gem "posthog-ruby", "~> 3.49", require: false

# SSE frame parser for the mcp gem's HTTP CLIENT. The gem leaves it out of its
# gemspec so server-only users don't carry it, and `require`s it lazily the
# first time a Streamable HTTP server answers `content-type: text/event-stream`
# — which most remote MCP servers do, GitHub's included. Absent from the bundle
# that require raises LoadError out of MCP::ToolListProbe and 500s connector
# installation, so it is a hard dependency for us, not an optional one.
gem "event_stream_parser", ">= 1.0"

group :development, :test do
  # Testing tools
  gem "factory_bot_rails"
  gem "faker"

  # Debugging tools
  gem "debug"
  gem "dotenv-rails", require: false
  gem "bullet"
  gem "pry-byebug"
  gem "pry-rails"

  gem "letter_opener"
  gem "letter_opener_web"
end

group :development do
  gem "foreman"

  # Rubocop and related gems
  gem "rubocop"
  gem "rubocop-factory_bot"
  gem "rubocop-minitest"
  gem "rubocop-performance"
  gem "rubocop-rails"
  gem "rubocop-rails-omakase"

  # Security tools
  gem "brakeman", require: false

  # Dependency license reports. Upstream license_finder (last release 7.2.1,
  # May 2024) caps rubyzip below 3, which holds us on a rubyzip with
  # GHSA-47m2-wp7j-p9vc. This fork is upstream 7.2.1 with only that cap raised
  # (pivotal/LicenseFinder#1063); pinned exactly because a single person
  # publishes it. Return to "license_finder" once upstream ships rubyzip 3.
  gem "license_finder-rubyzip3", "7.2.1.1", require: false
end

group :test do
  # Rails testing
  gem "minitest"
  gem "minitest-hooks"
  gem "minitest-mock"
  gem "minitest-power_assert"
  gem "mocha"
  # Coverage and mocking
  gem "simplecov", require: false
  gem "webmock"

  # System testing (Capybara + Cuprite headless-Chrome driver + SitePrism page objects)
  gem "capybara", ">= 3"
  gem "cuprite"
  gem "site_prism"
end

gem "shrine", "~> 3.12"
# Content types, for Shrine's determine_mime_type analyzer and the code that labels
# session logs and step outputs. Nothing else requires it: the app does not load
# Active Storage, which would.
gem "marcel", "~> 1.0"
gem "aws-sdk-s3", "~> 1.249"

# Bedrock runtime, for the cloud-connection health check: the only way to tell a user
# their permission set cannot actually invoke a model is to try. Claude Code hides
# Bedrock errors, so without this the failure surfaces as an agent that never answers.
# (STS, SSO and SSO-OIDC clients already ship inside aws-sdk-core.)
gem "aws-sdk-bedrockruntime", "~> 1.101"

# Bedrock control plane, for listing the inference profiles an account can actually invoke.
# That list is the only truthful model catalogue for a Bedrock connection — it includes the
# account's own application inference profiles, which is what enterprise deployments pin.
gem "aws-sdk-bedrock", "~> 1.111"

# AWS Marketplace metering. Only an installation bought through Marketplace ever
# calls it, and only from the pod whose service account carries the role.
gem "aws-sdk-marketplacemetering", "~> 1.122"

# Asked at registration what state the agreement is already in, because the
# event that would say so races the buyer's arrival on the fulfilment page.
gem "aws-sdk-marketplaceagreement", "~> 1.66"

# The queue a rule in the seller account delivers SaaS subscription events into.
# Unlike the metering call above, that queue is in THIS account, so it is read
# with the pod's own identity rather than the seller role.
gem "aws-sdk-sqs", "~> 1.134"
gem "image_processing", "~> 2.3"
gem "ruby-vips", "~> 2.3" # image_processing 2.0 no longer declares it; shrine.rb requires image_processing/vips

gem "faraday-retry", "~> 2.3"

# Metered billing for the hosted product. The official client rather than our own
# HTTP: webhook signature verification is the one part of this that must not be
# hand-rolled, and idempotency keys on retried writes come with it.
gem "stripe", "~> 22.0"

gem "lograge", "~> 0.16.0"

# Reads ONE credential format, not an application database. Kiro CLI keeps its login in
# a SQLite file rather than a JSON document, so Agents::KiroCliAdapter has to open that
# file to lift the bearer token and profile ARN its API calls need. Every other runtime
# hands us JSON and needs nothing here.
gem "sqlite3", "~> 2.10"

# Time-based one-time codes: a step-up method in production, not just a test
# fixture — User#totp_secret and Auth::Methods::Totp both run on it.
gem "rotp", "~> 6.4"

# Renders the otpauth:// URI as the QR an authenticator app scans. Server-side so
# the enrolment payload stays one response and no QR library reaches the bundle.
gem "rqrcode", "~> 3.1"

# Docker API for container management
gem "docker-api", "~> 2.5"

# Kubernetes API client for container runtime
gem "kubeclient", "~> 4.13"
gem "websocket", "~> 1.2"

# Temporal (Ruby worker/client)
# Note: temporal-ruby is early; validate in dev.
# gem "temporal-ruby", "~> 0.1"

gem "stackprof", "~> 0.2.28"

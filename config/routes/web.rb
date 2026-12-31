# frozen_string_literal: true

# Everything the web process serves except /up and MCP, drawn by config/routes.rb
# in every process but the runner gateway.

# ActionCable WebSocket endpoint
mount ActionCable.server => "/cable"

# Credential vending for agent containers (Amazon Bedrock and friends). Called by the
# in-container credential_process helper, authenticated by a derived per-session key
# rather than a user session — see CloudAuth::SessionKey.
post "/cloud/aws/credentials", to: "cloud_credentials#create"

# The OpenID Connect issuer customer-owned Entra apps trust for Azure DevOps
# (docs/design/azure-devops-integration.md §15.1), fetched by Entra without credentials.
# Drawn before the AWS routes below, which would otherwise take `azure-devops` for an
# issuer key and answer 404.
get "/oidc/azure-devops/.well-known/openid-configuration", to: "azure_devops/issuer#discovery", format: false,
                                                           as: :azure_devops_oidc_discovery
get "/oidc/azure-devops/jwks", to: "azure_devops/issuer#jwks", format: false, as: :azure_devops_oidc_jwks

# The OpenID Connect issuer of each Cloud access integration
# (docs/design/cloud-access-integration.md), fetched by AWS STS and Google STS without credentials.
get "/oidc/:issuer_key/.well-known/openid-configuration", to: "oidc_issuer/issuer#discovery", format: false,
                                                        as: :oidc_issuer_discovery
get "/oidc/:issuer_key/jwks", to: "oidc_issuer/issuer#jwks", format: false, as: :oidc_issuer_jwks

# Git credential vending for Azure DevOps repositories, posted to by the
# in-container `git-credential-aixle-azure` helper. Authenticated by a derived
# per-session key (AzureDevops::GitSessionKey), NOT by the session's mcp_key —
# see the controller for why. Not an MCP tool and not in any tool list.
post "/azure/git/credentials", to: "azure_git_credentials#create"
post "/agents/git/credentials", to: "git_credentials#create"

# A session archive an agent container puts or fetches where the storage cannot sign
# its own URLs (Uploads::ContainerTransfer). Authenticated by the token in the query.
put "/agents/storage", to: "container_storage#update"
get "/agents/storage", to: "container_storage#show"

# Credential write-back from agent containers: the in-container watcher posts an auth
# file here as soon as the CLI rotates it, so a container that dies without cleanup no
# longer takes the rotation with it. Authenticated by a derived per-session key
# (Agents::SessionKey), like the two vending endpoints above.
post "/agents/credentials", to: "agent_credential_sync#create"
post "/agents/credentials/refresh", to: "agent_credential_sync#refresh"

# CSP violation report sink (report-only mode, M-16). Browsers POST here with
# Content-Type application/csp-report; no session/CSRF token is sent.
post "/csp-violation-report-endpoint", to: "csp_reports#create"

# GitHub webhook endpoint (public, no session auth — verified via HMAC signature)
post "/webhooks/github", to: "webhooks/github#receive"

# GitLab webhook endpoint (public, no session auth — verified via per-repository secret)
post "/webhooks/gitlab", to: "webhooks/gitlab#receive"

# Stripe's account of what happened to a subscription. The signature is the
# authentication; the URL is not a secret and grants nothing on its own.
post "/webhooks/stripe", to: "webhooks/stripe#receive", as: :stripe_webhook

# Azure DevOps Service Hooks. The endpoint id ROUTES a delivery to one
# subscription and is not a secret: Azure authenticates with HTTP basic auth
# and sends no signature, so the subscription's own password is the credential.
post "/webhooks/azure_devops/:endpoint_id", to: "webhooks/azure_devops#receive",
                                            as: :azure_devops_webhook

# Generic inbound webhook gateway (arbitrary sources, public — verified
# per-endpoint via WebhookEndpoint#verification_strategy on the raw body).
post "/webhooks/in/:slug", to: "webhooks/ingress#receive", as: :webhook_ingress
# Raw MIME from a self-hoster's mail server (docs/design/email-triggers.md §5.2).
post "/webhooks/email/raw", to: "webhooks/email_raw#receive", as: :email_raw_webhook
post "/webhooks/trackers/app/jira", to: "webhooks/trackers#receive_app", as: :tracker_app_webhook
post "/webhooks/trackers/app/linear", to: "webhooks/trackers#receive_linear_app", as: :tracker_linear_app_webhook
post "/webhooks/trackers/:endpoint_token", to: "webhooks/trackers#receive", as: :tracker_webhook
# The Aixle Flow YouTrack app's side of Connect: public, CORS for any origin
# (config/initializers/cors.rb), authenticated by each pairing's secret.
post "/integrations/youtrack/pairings", to: "integrations/youtrack_pairings#create", as: :youtrack_pairings
get "/integrations/youtrack/pairings/:id", to: "integrations/youtrack_pairings#show", as: :youtrack_pairing
post "/integrations/youtrack/pairings/:id/complete", to: "integrations/youtrack_pairings#complete",
                                                     as: :complete_youtrack_pairing

# Multi-workspace Slack Events API endpoint (public — verified centrally with
# the app signing secret, then routed by team_id to the workspace's install).
# The Aixle Flow Forge app's remote endpoints (bitbucket-app/manifest.yml).
# Every call carries a Forge Invocation Token; the UI ones come from the
# app's page in Bitbucket workspace settings.
scope "/webhooks/bitbucket/forge", controller: "webhooks/bitbucket_forge", as: :bitbucket_forge do
  post :lifecycle
  post :events
  post :heartbeat
  post :uninstall
  post "ui/status", action: :status, as: :status
  post "ui/connect", action: :connect, as: :connect
  post "ui/disconnect", action: :disconnect, as: :disconnect
end
post "/webhooks/slack/events", to: "webhooks/slack#events", as: :slack_events_webhook
post "/webhooks/slack/interactions", to: "webhooks/slack#interactions", as: :slack_interactions_webhook
post "/webhooks/slack/commands", to: "webhooks/slack#commands", as: :slack_commands_webhook
post "/webhooks/teams/activities", to: "webhooks/teams#activities", as: :teams_activities_webhook

# Public asset share links (no session auth — reachable by anyone with the
# token). The viewer renders the asset inside a sandboxed iframe; the token
# lives on the asset so the URL is stable across versions.
get "/share/:token", to: "web/public_assets#show", as: :public_asset
get "/share/:token/raw", to: "web/public_assets#raw", as: :public_asset_raw

# Where AWS Marketplace sends a buyer who has just subscribed to the SaaS
# listing. The POST is cross-site and carries no session cookie — SameSite=Lax
# withholds it — so it only exchanges the token and hands the licence to the
# GET below in a signed ticket. This is the product's fulfilment URL, and it
# must stay reachable without authentication of any kind.
post "marketplace/aws/register", to: "web/marketplace_registrations#create",
                                 as: :marketplace_registration_landing
# The same path on GET. AWS fetches the fulfilment URL when it is set and
# refuses one that does not answer 200, so a POST-only route cannot be given
# to them at all -- and anyone who keeps the link arrives this way too.
get "marketplace/aws/register", to: "web/marketplace_registrations#landing"
get "marketplace/aws/continue", to: "web/marketplace_registrations#show",
                                as: :marketplace_registration
# A buyer whose email domain already has a workspace cannot create a second
# one, so instead they ask the administrators of that one to apply the
# subscription. The first POST only sends a link to the address they typed;
# the GET is that link, which shows a button and nothing more -- as the magic
# link below, so that a mail scanner opening it proves nothing -- and the
# second POST is the button, which proves the address and raises the request.
# All unauthenticated, like the fulfilment URL above: the buyer was signed out
# on arrival and has nothing to sign in as yet.
post "marketplace/aws/proposal", to: "web/marketplace_proposals#create",
                                 as: :marketplace_proposal
get "marketplace/aws/proposal", to: "web/marketplace_proposals#show",
                                as: :marketplace_proposal_link
post "marketplace/aws/proposal/confirm", to: "web/marketplace_proposals#confirm",
                                         as: :confirm_marketplace_proposal

# Per-company OIDC sign-in (CAP-3). One deployment-wide callback; which
# connection issued the code is carried in the SIGNED state, never in the path.
# Step one of signing in: an address, and nothing else. What comes back is
# decided by its DOMAIN — never by whether an account exists, which would make
# this an oracle for which addresses are registered.
post "login/identify", to: "web/oidc_sessions#identify", as: :login_identify
# Emailed single-use sign-in links (CAP-4). The GET only CONFIRMS; the POST
# consumes. Mail scanners fetch every URL in a message, and a link that signed
# people in on GET would be burned before its owner ever clicked it.
# Passkeys (CAP-4). Registration is for a signed-in person; sign-in is
# anonymous, because a discoverable credential names its own account.
# Time-based one-time codes, enrolled by the person they belong to (CAP-4).
post "totp", to: "web/totp#create", as: :totp
post "totp/confirm", to: "web/totp#confirm", as: :confirm_totp
delete "totp", to: "web/totp#destroy"

post "passkeys/options", to: "web/passkeys#options", as: :passkey_options
post "passkeys", to: "web/passkeys#create", as: :passkeys
delete "passkeys/:id", to: "web/passkeys#destroy", as: :passkey
post "login/passkey/options", to: "web/passkey_sessions#options", as: :passkey_login_options
post "login/passkey", to: "web/passkey_sessions#create", as: :passkey_login

post "login/magic", to: "web/magic_links#create", as: :request_magic_link
get "login/magic/:token", to: "web/magic_links#show", as: :magic_link
post "login/magic/:token", to: "web/magic_links#confirm", as: :confirm_magic_link
post "auth/oidc/:id/start", to: "web/oidc_sessions#start", as: :oidc_start
get "auth/oidc/callback", to: "web/oidc_sessions#callback", as: :oidc_callback

# OmniAuth callbacks (path_prefix = /auth)
get "auth/:provider/callback", to: "web/sessions#omniauth", as: :auth_callback
get "auth/failure", to: "web/sessions#failure", as: :auth_failure

# SCIM 2.0 (CAP-6). The bearer token decides the company; there is deliberately
# no tenant in the path, so a leaked URL reveals nothing and grants nothing.
#
# The paths are spelled out rather than drawn with `resources` for two reasons,
# and both are invisible to a request test that picks its own URLs:
#
#  * SCIM fixes the path as "/Users", capital U. Every provider appends it to
#    the base URL we hand out, and Scimitar advertises it that way in
#    ResourceTypes — while Rails routing is case-sensitive, so `resources`
#    answers "/scim/users" and 404s the only spelling a real client sends.
#  * PUT and PATCH are different operations here. Scimitar's #replace takes a
#    whole resource, #update takes a PATCH "Operations" body; `resources` maps
#    both verbs onto #update, so a provider's PUT would be read as a patch.
namespace :scim do
  mount Scimitar::Engine, at: "/"

  # Named explicitly, and suppressed where a name would be meaningless. Left
  # to itself Rails derives one from the literal segment — "scim_Users", with
  # the capital, and then a bare "scim" for the next route on the same path,
  # which reads as the engine root rather than a member.
  get    "Users",     to: "users#index",   as: :users
  post   "Users",     to: "users#create",  as: nil
  get    "Users/:id", to: "users#show",    as: :user
  put    "Users/:id", to: "users#replace", as: nil
  patch  "Users/:id", to: "users#update",  as: nil
  delete "Users/:id", to: "users#destroy", as: nil
end

namespace :api, defaults: { format: :json } do
  namespace :v1 do
    resources :assets, only: [] do
      collection do
        get :presign
        # Dev/test stand-in for S3. @uppy/aws-s3 v6 uploads with a raw PUT, so the object
        # key has to travel in the path: the plugin derives the file's uploadURL from the
        # presigned URL minus its query string, and the frontend reads the cache id back
        # out of that path. `format: false` keeps Rails from treating a trailing `.json`
        # or `.md` in the key as a response format.
        put "upload/*key", action: :upload, as: :upload, format: false
      end
    end

    namespace :internal do
      get "ws_auth", to: "ws_auth#show"
      post "usage_statistics", to: "usage_statistics#create"
      # The runner-relay service's short calls (docs/design/agent-runtimes/runner-relay.md §8.2).
      namespace :runner_relay do
        resources :holders, only: :show, param: :route_token
        resources :checks, only: :create
      end
      # The MCP proxy's authorization of each request (docs/design/mcp-step-tool-allowlist.md §4.2).
      namespace :mcp_proxy do
        resources :authorizations, only: :create
      end
      # The `pages` service's calls (docs/design/interactive-pages.md §6.2).
      resources :pages, only: :show, param: :public_id do
        member do
          post :unlock
          get :messages
          post :messages, action: :create_message
          post :wake
          post :reviews, action: :create_review
          get :app_target
        end
      end
    end

    resources :terminal_sessions, only: %i[show create destroy] do
      member do
        post :finish
        post :suspend
        post :restore
        post :reset
        get :terminal_log
        get :chat
        post :chat_message
        post :chat_stop
      end
    end

    # Cloud-provider connections (Amazon Bedrock via IAM Identity Center). One per
    # user, driven from the browser: create → poll → complete.
    namespace :cloud do
      resource :aws_connection, only: %i[show create destroy], controller: "aws_connections" do
        post :poll
        post :complete
        # Vends credentials and invokes a model, because Claude Code hides Bedrock
        # errors and this is the only way a user sees why their connection fails.
        post :health
      end
    end

    scope "company/:company_slug", module: :company, as: :company do
      resources :assets, only: %i[create update destroy] do
        member do
          get :download
          delete :share, action: :unshare
        end
        collection do
          post :bulk_actions
        end
      end

      # Folder identity is a `path` string, not a numeric id (a folder can exist purely
      # derived from asset paths, with no row of its own) — so these are addressed by
      # path in the request body rather than as RESTful member routes.
      post "folders", to: "folders#create"
      patch "folders/relocate", to: "folders#relocate"
      delete "folders", to: "folders#destroy"
    end

    resources :projects, only: [] do
      scope module: :projects do
        resources :assets, only: %i[create update destroy] do
          member do
            get :download
            delete :share, action: :unshare
          end
          collection do
            post :bulk_actions
          end
        end

        post "folders", to: "folders#create"
        patch "folders/relocate", to: "folders#relocate"
        delete "folders", to: "folders#destroy"

        resources :entity_versions, only: %i[index show] do
          member do
            post :revert
          end
          collection do
            post :restore
          end
        end

        # Every trigger of the project's workflows; writes go through the workflow's own.
        resources :triggers, only: %i[index]
        # Chat channels connected to the project's company, and the codes that connect them.
        resources :chat_channels, only: %i[index destroy]
        resources :chat_connect_codes, only: %i[create show]

        resources :mcp_servers, only: [] do
          scope module: :mcp_servers do
            resource :tool_catalog, only: %i[show create]
          end
        end

        resources :workflows, only: %i[show update destroy] do
          scope module: :workflows do
            resources :steps, only: %i[index show create update destroy] do
              collection do
                patch :reorder
              end
            end
            resources :triggers, only: %i[index create update destroy] do
              # An email trigger's address: a new one, its paused replies, what reached it.
              member do
                post :rotate_email_address
                post :resume_email_replies
                get :emails
              end
            end
            resources :runs, only: %i[index]
            resource :aggregate, only: %i[update] do
              post :check
            end
            resource :model_suggestions, only: %i[create]
            resource :draft, only: %i[create destroy] do
              get :changes
              post :apply
            end
          end
        end

        resources :workflow_runs, only: [] do
          resources :workflow_run_assets, only: %i[index destroy] do
            member do
              post :export
              get :download
              delete :share, action: :unshare
            end
            collection do
              post :export_all
            end
          end
        end

        resource :board, only: %i[create update destroy], controller: "board"
        resources :keyed_boards, path: "boards", controller: "boards", param: :key,
                                 only: %i[index show create update destroy]
        scope module: :board do
          resources :view_presets, only: %i[index create destroy]
          resources :fields, only: %i[index create update destroy] do
            collection do
              patch :reorder
            end
          end
          resources :columns do
            collection do
              patch :reorder
            end
            scope module: :columns do
              resource :workflow_binding, only: %i[show create update destroy]
            end
          end
          resources :activities, only: %i[index]
          resources :moves, only: %i[index]
          resources :tasks do
            collection do
              post :bulk_actions
            end
            member do
              patch :move
              patch :archive
              patch :unarchive
              post :trigger_workflow
              get :workflow_runs
            end
            scope module: :task do
              resources :comments, only: %i[index create update destroy]
              resources :mentions, only: %i[update]
              resources :assets, only: %i[index create destroy] do
                member { delete :share, action: :unshare }
              end
              resources :gates, only: %i[destroy]
              resources :transitions, only: %i[index]
              resources :activities, only: %i[index show]
              resource :statistics, only: %i[show]
              resource :budget, only: %i[update]
            end
          end
        end
      end
    end
  end
end

namespace :admin do
  root to: "dashboards#show"

  concern :file_downloads do
    get :download, on: :member
  end

  resources :users do
    member do
      post :impersonate
      post :stop_impersonate
      post :restore
      delete :sign_out_everywhere
      delete :permanent_destroy
    end
  end
  resources :companies do
    resources :invitations, only: %i[new create], controller: "company_invitations" do
      post :resend, on: :member
    end
    resources :owners, only: %i[update destroy], controller: "company_owners"
  end
  resources :projects do
    resource :move, only: %i[new create show], controller: "project_moves"
  end
  resources :project_collaborators
  resources :agent_credentials
  resources :terminal_sessions, only: %i[index show]
  resources :session_logs, only: %i[index show], concerns: :file_downloads
  resources :assets, only: %i[index show]
  resources :asset_versions, only: %i[index show], concerns: :file_downloads
  resources :tool_results, only: %i[index show], concerns: :file_downloads

  resources :agents, only: %i[index show]
  resources :boards, only: %i[index show]
  resources :board_activities, only: %i[index show]
  resources :board_columns, only: %i[index show]
  resources :board_tasks, only: %i[index show]
  resources :board_view_presets, only: %i[index show]
  resources :column_transitions, only: %i[index show]
  resources :column_workflow_bindings, only: %i[index show]
  resources :config_items, only: %i[index show]
  resources :integrations, only: %i[index show]
  resources :mcp_servers, only: %i[index show]
  resources :oauth_clients, only: %i[index show]
  resources :oauth_credentials, only: %i[index show]
  resources :repositories, only: %i[index show]
  resources :pages, only: %i[index show] do
    member do
      post :take_down
      post :restore
    end
  end
  resources :skills, only: %i[index show]
  resources :tools, only: %i[index show]
  resources :tool_files, only: %i[index show], concerns: :file_downloads
  resources :workflows, only: %i[index show]
  resources :workflow_runs, only: %i[index show]
  resources :workflow_run_assets, only: %i[index show], concerns: :file_downloads
  resources :steps, only: %i[index show]
  resources :step_runs, only: %i[index show]
  resources :sub_steps, only: %i[index show]
  resources :sub_step_runs, only: %i[index show]
  resources :task_comments, only: %i[index show]
  resources :task_assets, only: %i[index show], concerns: :file_downloads
  resources :usage_statistics, only: %i[index show]
  resources :session_concurrency_limits
  resources :operator_actions, only: %i[index show]
  # Partner agencies (docs/design/agency-partners.md §8.3).
  resources :agencies, except: %i[destroy] do
    member do
      post :suspend
      post :reactivate
      post :terminate
      post :add_staff
      post :attach
      post :end_attachment
      post :add_own_workspace
      delete :remove_own_workspace
      post :revoke_row
    end
  end
  resources :agency_client_requests, only: %i[index show] do
    member do
      post :approve
      post :reject
    end
  end
  # Not an Administrate resource: manual triggers for the mirrored catalogs, so a
  # fresh deployment does not sit on an empty catalog until the first scheduled run.
  resources :catalog_syncs, only: %i[index create]
  # Not Administrate resources either: most declared flags have no row, and the
  # pages are about the value each company ends up with.
  resources :feature_flags, only: %i[index show update], param: :key do
    post :turn_off_everywhere, on: :member
    resources :overrides, only: %i[create destroy], param: :company_id, controller: "feature_flag_overrides"
    resources :project_overrides, only: %i[create destroy], param: :project_id, controller: "feature_flag_project_overrides"
  end
  resource :session_admission, only: %i[show]
  resource :dashboard, only: %i[show] do
    get :waits, to: "dashboard_companies#waits"
    get :first_hours, to: "dashboard_companies#first_hours"
    resources :companies, only: %i[show], controller: "dashboard_companies" do
      get :hours, on: :member
    end
  end
end

scope module: :web, defaults: { format: :html } do
  root "home#show"
  mount OasRails::Engine => "/api-docs"
  mount(LetterOpenerWeb::Engine, at: "/letter_opener") if Rails.env.development?

  get "docs", to: "docs#show", as: :docs
  get "docs/*slug", to: "docs#show", as: :docs_page, constraints: { slug: /[^\/]+/ }
  get "changelog", to: "changelog#show", as: :changelog

  # The admin's dashboard for a dashboard viewer, who is not a superadmin
  # (docs/design/tenant-usage-report.md §7.2).
  resource :dashboard, only: %i[show] do
    get :waits, to: "dashboard_companies#waits"
    get :first_hours, to: "dashboard_companies#first_hours"
    resources :companies, only: %i[show], controller: "dashboard_companies" do
      get :hours, on: :member
    end
  end

  # What Flow does, what a queue costs and the ROI model the sales team
  # quotes. Public: the signup form links to it, and its reader has no
  # account yet.
  get "how-it-works", to: "how_it_works#show", as: :how_it_works

  # The template catalog is public (design D16): anyone can browse it; an
  # install goes through company/template_installs and needs a sign-in.
  get "templates", to: "templates#index", as: :templates
  get "templates/:namespace/:slug", to: "templates#show", as: :template,
                                    constraints: { namespace: /[a-z0-9-]+/, slug: /[a-z0-9-]+/ }
  get "templates/:namespace/:slug/install", to: "templates#install", as: :install_template,
                                            constraints: { namespace: /[a-z0-9-]+/, slug: /[a-z0-9-]+/ }

  get "login", to: "sessions#new", as: :login
  post "login", to: "sessions#create"
  delete "logout", to: "sessions#destroy", as: :logout

  # Forgotten passwords. Like a sign-in link, the emailed link's GET only opens
  # the form; the PATCH is what spends it.
  get "password/reset", to: "password_resets#new", as: :new_password_reset
  post "password/reset", to: "password_resets#create", as: :password_resets
  scope constraints: { token: /[^\/]+/ } do
    get "password/reset/:token", to: "password_resets#edit", as: :edit_password_reset
    patch "password/reset/:token", to: "password_resets#update", as: :password_reset
  end

  # The platform operator's own door. /login decides what to offer by the
  # address's domain, and the operator's domain belongs to no workspace, so
  # that screen never reaches a password for them (AD-19: a password and
  # authentication codes, nothing else).
  get "admin/login", to: "admin_sessions#new", as: :admin_login
  post "admin/login", to: "admin_sessions#create"

  # Step-up re-authentication (AD-5). Reached when a live session does not
  # satisfy the company it is trying to enter; never a sign-out.
  get "step_up", to: "step_ups#new", as: :step_up
  post "step_up", to: "step_ups#create"

  # Invitation acceptance (public — the signed token is the credential).
  # Tokens can contain dots, which format negotiation would otherwise eat.
  scope constraints: { token: /[^\/]+/ } do
    get "invitations/:token", to: "invitations#show", as: :invitation
    post "invitations/:token/accept", to: "invitations#accept", as: :accept_invitation
    post "invitations/:token/decline", to: "invitations#decline", as: :decline_invitation
    post "invitations/:token/signup", to: "invitations#signup", as: :signup_invitation
  end

  scope "legal", controller: "legal", as: "legal" do
    get "/", action: :index
    get "privacy_policy", action: :privacy_policy
    get "subprocessors", action: :subprocessors
    get "terms_of_service", action: :terms_of_service
    get "terms_of_use", action: :terms_of_use
  end
  resource :legal_acceptance, only: %i[show create], path: "legal/accept"
  # Where the documents lived before /legal, still linked from outside.
  get "privacy-policy", to: redirect("/legal/privacy_policy")
  get "terms-of-service", to: redirect("/legal/terms_of_service")

  resource :profile, only: %i[show update], controller: "profile" do
    get :usage, on: :member
    get :mcp, on: :member
    put :update_default_model, on: :member
    delete :destroy_credential, on: :member
    post :regenerate_mcp_token, on: :member
    delete :sign_out_other_sessions, on: :member
    delete :disable_mcp_token, on: :member
    patch :update_mcp_tools, on: :member
    # Passkeys, one-time codes and live sessions — the person's own security
    # surface (CAP-4, AD-18).
    get :security, on: :member
  end
  # Accounts the person connected (GitHub) and what agents may do with them, per
  # project (docs/design/github-user-identity.md §4.2).
  scope "profile", as: :profile, module: :profile do
    resources :connections, only: %i[index destroy], param: :provider do
      resources :act_as_consents, only: :update, param: :project_id
    end
    # Apps connected to the personal MCP through OAuth (MCPAuthGrant).
    resources :mcp_apps, only: :destroy
    # Aixle's own apps signed in as the person (docs/design/client-api.md).
    resources :signed_in_apps, only: :destroy
    resource :notifications, only: %i[show update] do
      post :reset, on: :member
    end
    resources :notification_mutes, only: %i[create destroy], param: :project_id
    # Turning off the Inbox for a whole workspace (docs/design/agency-partners.md §6.5).
    resources :notification_company_mutes, only: %i[create destroy], param: :company_id
  end
  # What needs attention across every workspace the person is in
  # (docs/design/agency-partners.md §6.5).
  get "attention", to: "attention#index", as: :attention

  # Agencies (docs/design/agency-partners.md). The links an agency's mail carries,
  # then the agency console.
  get "agency_invitations/:token", to: "agency_invitations#show", as: :agency_invitation
  post "agency_invitations/:token", to: "agency_invitations#create"
  get "agency_proposals/:token", to: "agency_proposals#show", as: :agency_proposal
  post "agency_proposals/:token", to: "agency_proposals#create"
  scope "agency/:agency_slug", module: :agency, as: :agency, constraints: { agency_slug: /[a-z0-9-]+/ } do
    get "/", to: "dashboards#show", as: :console
    get "dashboard/waits", to: "dashboard_companies#waits", as: :dashboard_waits
    get "dashboard/first_hours", to: "dashboard_companies#first_hours", as: :dashboard_first_hours
    get "dashboard/companies/:id", to: "dashboard_companies#show", as: :dashboard_company
    get "dashboard/companies/:id/hours", to: "dashboard_companies#hours", as: :dashboard_company_hours
    get "dashboard", to: "dashboards#show", as: :dashboard
    get "attention", to: "attention#show", as: :attention
    resources :clients, only: %i[index show] do
      post :release, on: :member
    end
    resources :client_requests, only: %i[create destroy] do
      post :resend, on: :member
    end
    resources :staff, only: %i[index create update destroy] do
      post :resend, on: :member
    end
    resource :agents, only: [] do
      get :connect
    end
    resources :templates, only: %i[index destroy] do
      post :install, on: :collection
    end
  end
  # The person's Inbox, across every company they belong to (docs/design/notifications.md).
  resources :notifications, only: %i[index show update] do
    post :mark_all_read, on: :collection
  end
  get "mcp-oauth/authorize", to: "mcp_authorizations#new", as: :mcp_oauth_authorize
  post "mcp-oauth/authorize", to: "mcp_authorizations#create"
  get "mcp-oauth/authorize/step_up", to: "mcp_authorizations#step_up", as: :mcp_oauth_step_up
  resources :sign_in_methods, only: %i[create destroy], path: "profile/sign_in_methods"
  patch "profile/password", to: "passwords#update", as: :profile_password
  # The confirmation link a stranger is emailed: opening it is the proof of
  # the address, and the only thing that writes the company.
  resource :workspace, only: %i[new create], controller: "workspaces" do
    get :confirm, on: :member
  end
  resource :onboarding, only: %i[show update], controller: "onboarding"

  # A page by its public id, for a visitor of one that opens in Flow only.
  get "pages/:public_id", to: "page_links#show", as: :page_link, constraints: { public_id: /[a-zA-Z0-9]+/ }

  # The organization-visible member profile. Company-scoped like everything
  # under /company, but person-shaped: it is linked from every place a
  # colleague's name appears, and "/company/<slug>/users/12" would read as an
  # admin screen rather than as that person's page.
  get "company/:company_slug/user/:id", to: "company/users#show", as: :user, constraints: { id: /\d+/ }
  get "user/:id", to: "unscoped_company_paths#show", constraints: { id: /\d+/ }

  # Slack OAuth callback — one deployment-wide redirect URI registered on the
  # Slack app; the project is carried in the signed `state`, not the path.
  get "integrations/slack/oauth/callback", to: "integrations/slack_oauth#callback", as: :slack_oauth_callback
  # A Slack sender linking their Slack account to their Aixle one. Sign in with
  # Slack returns below the install's redirect URL, which Slack accepts as is.
  get "integrations/slack/oauth/callback/link", to: "integrations/slack_links#complete", as: :slack_link_callback
  get "integrations/slack/link/:token", to: "integrations/slack_links#show", as: :slack_link
  post "integrations/slack/link/:token/sign_in", to: "integrations/slack_links#sign_in", as: :slack_link_sign_in
  # The one redirect URI registered on Aixle's Atlassian OAuth app.
  get "integrations/jira/oauth/callback", to: "integrations/jira_oauth#callback", as: :jira_oauth_callback
  # The one redirect URI registered on Aixle's Linear OAuth app.
  get "integrations/linear/oauth/callback", to: "integrations/linear_oauth#callback", as: :linear_oauth_callback
  get "integrations/gitlab/oauth/callback", to: "integrations/gitlab_oauth#callback", as: :gitlab_oauth_callback
  # Where a signed-in user approves, by its code, a pairing the Aixle Flow
  # YouTrack app started.
  get "integrations/youtrack/connect", to: "integrations/youtrack_connect#show", as: :youtrack_connect
  post "integrations/youtrack/connect", to: "integrations/youtrack_connect#create"
  # Where a signed-in user confirms the Connect a Bitbucket workspace
  # administrator started in the Aixle Flow app; the pairing rides in the
  # link's fragment and reaches these two in request bodies.
  get "integrations/bitbucket/connect", to: "integrations/bitbucket_connect#show", as: :bitbucket_connect
  post "integrations/bitbucket/connect/preview", to: "integrations/bitbucket_connect#preview", as: :bitbucket_connect_preview
  post "integrations/bitbucket/connect", to: "integrations/bitbucket_connect#create"
  # Redirect URI on Aixle's Entra application for an administrator's sign-in.
  get "integrations/azure_devops/oauth/callback", to: "integrations/azure_devops_oauth#callback",
                                                  as: :azure_devops_oauth_callback
  # Microsoft Teams: the approval link a Microsoft 365 administrator opens
  # (no Aixle account needed — the link is the credential), and the two
  # redirect URIs registered on the bot's Entra application.
  get "integrations/teams/approve/:token", to: "integrations/teams_approvals#show", as: :teams_approval
  # POSTs with the page's CSRF token: another site must not be able to walk an
  # administrator's browser from the approval page into the Microsoft sign-in.
  post "integrations/teams/approve/:token/sign_in", to: "integrations/teams_approvals#sign_in",
                                                    as: :teams_approval_sign_in
  post "integrations/teams/approve/:token/file_access", to: "integrations/teams_approvals#file_access",
                                                        as: :teams_approval_file_access
  get "integrations/teams/approve/:token/package", to: "integrations/teams_approvals#package",
                                                   as: :teams_approval_package
  get "integrations/teams/callback", to: "integrations/teams_approvals#callback", as: :teams_sign_in_callback
  get "integrations/teams/file_access/callback", to: "integrations/teams_approvals#file_access_callback",
                                                 as: :teams_file_access_callback
  # A Teams sender linking their Teams account to their Aixle one. The Microsoft
  # sign-in returns through the approval callback, which hands it on here.
  get "integrations/teams/link/:token", to: "integrations/teams_links#show", as: :teams_link
  post "integrations/teams/link/:token/sign_in", to: "integrations/teams_links#sign_in", as: :teams_link_sign_in
  get "integrations/teams/link_callback", to: "integrations/teams_links#complete", as: :teams_link_callback

  # Unified OAuth (RFC oauth-unification §4.2). One deployment-wide callback for
  # every provider; the provider + all routing data are carried in a signed,
  # single-use `state`. PKCE is mandatory (OAuth 2.1).
  # Public RFC "Client ID Metadata Document" (CIMD). When an MCP authorization
  # server supports CIMD, this URL is our client_id and the AS dereferences it.
  get "oauth/client-metadata.json", to: "oauth#client_metadata", as: :oauth_client_metadata
  post "oauth/:provider/authorize", to: "oauth#authorize", as: :oauth_authorize
  get "oauth/callback", to: "oauth#callback", as: :oauth_callback
  # MCP OAuth 2.1 connect (oauth-unification §5): discovery + dynamic client
  # registration, then the SAME consent flow as #authorize. The mcp_server_id
  # sources the discovered DCR client; the callback stays the shared oauth_callback.
  post "oauth/mcp/:mcp_server_id/connect", to: "oauth#mcp_connect", as: :oauth_mcp_connect
  # Links (a reconnect email, a page from before connect became a POST) land on
  # the server's page instead: a GET must not start anything.
  get "oauth/mcp/:mcp_server_id/connect", to: "oauth#mcp_connect_page"

  # A company's pages carry it in the path, /company/<slug>/…, so a link names
  # its company and every tab stays in its own. Left unscoped is what belongs to
  # no one company.
  namespace :company do
    # Self-removal ("Leave company" on the profile page) — id is the
    # MEMBERSHIP id, and it may belong to any of the user's companies.
    resources :memberships, only: %i[destroy] do
      patch :pin, on: :member
    end
    # GitHub App setup callback: one global endpoint, registered on the App
    # under this path; the project target is carried in `state`.
    get "integrations/github_setup", to: "integrations/github_setup#github_setup",
        as: :integrations_github_setup
  end

  scope "company/:company_slug", module: :company, as: :company do
    post "feedback", to: "feedback#create", as: :feedback
    # Getting started and the product tour (docs/design/product-tour.md).
    resource :getting_started, only: :show, controller: "getting_started"
    post "getting_started/build_with_ai", to: "getting_started#build_with_ai", as: :getting_started_build_with_ai
    resource :product_tour, only: :update
    resources :members, only: %i[index create update destroy] do
      post :resend, on: :member
    end
    resource :settings, only: %i[show update], controller: "settings"
    # What waits for a worker and how the projects get workers. Hosted product only.
    resource :workers, only: :show, controller: "workers"
    patch "workers/projects", to: "workers#update", as: :workers_projects
    post "workers/waiting/:id/move_to_top", to: "workers#move_to_top", as: :workers_move_to_top
    post "workers/running/:id/suspend", to: "workers#suspend", as: :workers_suspend
    # The second tab of company settings: everything that decides how a person
    # gets into this workspace. It reads as settings, so it lives under them —
    # but its controls apply on the spot, which is why it is a page of its own
    # rather than another card inside the settings form's single Save.
    get "settings/access", to: "auth_policies#index", as: :settings_access
    # Which sign-in methods this company accepts (AD-4). The id is an
    # IdentityProvider id: a deployment-scoped provider or one of this
    # company's own connections.
    resources :auth_policies, only: :update
    # Checking the DNS record. A POST because it is what switches domain
    # auto-join on, not a question about the current state.
    resource :domain_verification, only: :create, controller: "domain_verifications"
    # Card entry. Everything after it happens on Stripe's page and comes back
    # as a webhook, so there is nothing here to show and nothing to update.
    resource :billing_checkout, only: :create, controller: "billing_checkouts"
    # The third tab of company settings: what the workspace pays, and the
    # controls that change it. Hosted product only.
    get "settings/billing", to: "billing#show", as: :settings_billing
    # The partner agency that works in this workspace (docs/design/agency-partners.md §8.2).
    get "settings/partner", to: "partners#show", as: :settings_partner
    resources :agency_requests, only: [], path: "settings/partner/requests" do
      member do
        post :accept
        post :decline
      end
    end
    # The company's own Google client and its people's connections through it
    # (docs/design/google-personal-connections.md §7).
    get "settings/google_workspace", to: "google_workspaces#show", as: :settings_google_workspace
    patch "settings/google_workspace", to: "google_workspaces#update"
    delete "settings/google_workspace", to: "google_workspaces#destroy"
    delete "settings/google_workspace/connections/:id", to: "google_workspaces#remove_connection",
                                                        as: :settings_google_workspace_connection
    # Company runners, another settings tab (docs/design/agent-runtimes/DESIGN.md
    # §3.2). `destroy` is the soft delete that revokes.
    resources :runners, path: "settings/runners", as: :settings_runners,
                        only: %i[index show create update destroy] do
      member do
        post :disable
        post :enable
        post :revoke
        post :registration_token
      end
      # A machine belongs to its runner. Revoke: the machine leaves for good (§9.3).
      resources :machines, only: [], controller: "runners/machines" do
        post :revoke, on: :member
      end
    end
    # Stopping at the end of the billing period, and taking that back before
    # the date arrives.
    resource :billing_cancellation, only: %i[create destroy], controller: "billing_cancellations"
    # The invoice whose failed payment stopped the workspace, paid on Stripe's page.
    resource :billing_invoice_payment, only: :create, controller: "billing_invoice_payments"
    # A subscription somebody bought in AWS Marketplace asking to be applied
    # to this workspace. `create` accepts it and `destroy` declines: accepting
    # changes who bills the workspace, so it is an administrator's decision
    # here and never an automatic consequence of the purchase.
    resource :marketplace_license_proposal, only: %i[create destroy],
             controller: "marketplace_license_proposals"
    # A company's own OIDC connections. Created disabled; enabling them goes
    # through the prove-before-enforce guard on auth_policies#update.
    resources :identity_providers, only: %i[create update destroy]
    # Directory sync (SCIM). One per company; the token is shown once.
    resource :scim_configuration, only: %i[create destroy]
    # Config items are Project-scoped only — managed under company/projects/:id/config_items.
    # Company-level integration management has been removed — integrations are project-scoped.
    resources :template_installs, only: %i[new create]
    resources :projects, only: %i[index show create destroy] do
      scope module: :projects do
        resources :overview, only: :index
        # Per-user star on the project tiles. Singular: there is at most one
        # favorite per (user, project), and the actor is always current_user.
        resource :favorite, only: %i[create destroy]
        get "board/map", to: "column_maps#show", as: :board_map
        resource :board, only: %i[show]
        get "board/:board_key", to: "boards#show", as: :board_by_key
        resources :tasks, only: %i[index show], param: :number
        resources :template_installs, only: %i[show] do
          resources :setup_items, only: %i[update]
        end
        resources :sessions, only: %i[index new show] do
          get :rows, on: :collection
          scope module: :sessions do
            resources :artifacts, only: :index do
              collection do
                post :review
              end
            end
          end
        end
        resources :workflows, only: %i[index create update destroy] do
          member do
            get :builder
            get :draft
            post :duplicate
          end
        end
        resources :workflow_runs, only: %i[index show create] do
          collection do
            get :latest
          end
          member do
            get :status
            post :cancel
            post :retry_step
            post :skip_step
          end
        end
        get "aixle_builder", to: "aixle_builder#show", as: :aixle_builder
        post "aixle_builder/start", to: "aixle_builder#start", as: :aixle_builder_start
        get "aixle_builder/:id/session", to: "aixle_builder#show_session", as: :aixle_builder_session
        post "aixle_builder/:id/finish", to: "aixle_builder#finish", as: :aixle_builder_finish
        # Pages and reviews (docs/design/interactive-pages.md §6.6, §6.9).
        resources :pages, only: %i[index show create update destroy] do
          member do
            post :password
            post :chat
            post :suspend
            post :wake
            post :app
            post :reset
            post :messages, action: :create_message
          end
        end
        resources :reviews, only: %i[index show] do
          member do
            post :submit
            post :accept
            post :reopen
          end
        end
        resources :assets, only: %i[index]
        resources :analytics, only: :index
        resources :repositories, only: %i[index create update destroy]
        resources :triggers, only: %i[index]
        resources :trackers, only: %i[index create update destroy] do
          member do
            get :statuses
          end
        end
        # `update` edits what a provider allows in place (Coder's pool
        # settings, a replacement GitLab/Coder/Azure token, Jira's projects);
        # a replacement token is verified against the provider first.
        # Bitbucket app mode: connect to a workspace the company bound, or learn
        # that the app has to be installed first.
        post "integrations/bitbucket_attach", to: "bitbucket_installations#create", as: :bitbucket_attach
        resources :integrations, only: %i[index create update destroy] do
          collection do
            get :slack_oauth_start
            get :github_app_install
            # A member who cannot install the App links an installation GitHub
            # lists for them, and picks one when it lists several.
            get :github_app_link
            post :github_app_link_pick
            # Azure DevOps self-service onboarding. `inspect` proves the
            # caller administers the organization and lists its projects;
            # `connect` entitles the application and records the binding.
            post :azure_devops_inspect, controller: "integrations/azure_devops"
            post :azure_devops_connect, controller: "integrations/azure_devops"
            # "Sign in with Microsoft" instead of an administrator PAT.
            get :azure_devops_sign_in
            # The customer's own Entra app (workload identity federation): no
            # administrator credential, the token exchange is the proof.
            post :azure_devops_federated_inspect, controller: "integrations/azure_devops"
            post :azure_devops_federated_connect, controller: "integrations/azure_devops"
            post :azure_devops_federated_script, controller: "integrations/azure_devops"
            # Jira: the OAuth app redirect, and the service-account check
            # that lists what a credential can see before it is saved.
            get :jira_oauth_start
            post :jira_inspect, controller: "integrations/jira"
            # Linear: the OAuth app redirect, and the API-key check that
            # lists the teams a key can see before it is saved.
            get :linear_oauth_start
            post :linear_inspect, controller: "integrations/linear"
            # GitLab: the OAuth app redirect that starts a service-account connection.
            get :gitlab_oauth_start
            # Coder: the templates a token can see, before the connection is saved.
            post :coder_templates, controller: "integrations/coder"
            # YouTrack: a pairing for the Aixle Flow app on the instance.
            post :youtrack_connect
            # Microsoft Teams: a pending connection and its approval link.
            post :teams_connect
          end
          member do
            post :test_connection
            # Azure DevOps: the projects a connection's edit dialog offers.
            get :azure_devops_projects, controller: "integrations/azure_devops"
            get :teams_package
            post :teams_link
            get :jira_projects, controller: "integrations/jira"
            get :coder_template_list, controller: "integrations/coder"
            get :github_projects, controller: "integrations/github"
            get :linear_teams, controller: "integrations/linear"
            get :gitlab_projects, controller: "integrations/gitlab"
            get :gitlab_boards, controller: "integrations/gitlab"
            get :jira_webhook
          end
        end
        # Aixle Insights: the company's connection, and this project's switches and mapping.
        resource :insights, only: %i[update], controller: "insights" do
          post :connect
          post :rotate
          delete :disconnect
          get :projects
        end
        # Cloud access: the project's issuer, the AWS roles its workflow steps may assume and
        # the Google service accounts they may act as.
        resource :cloud_access, only: [], controller: "cloud_access" do
          post :connect
          delete :disconnect
          resources :aws_roles, only: %i[create update destroy], controller: "aws_oidc_roles" do
            post :verify, on: :member
          end
          resources :google_roles, only: %i[create update destroy], controller: "google_roles" do
            post :verify, on: :member
          end
          resources :azure_roles, only: %i[create update destroy], controller: "azure_roles" do
            post :verify, on: :member
          end
        end
        resources :agents, only: %i[index create update destroy]
        # The project's runners and the company's; only the project's own are
        # managed here. `destroy` is the soft delete that revokes.
        resources :runners, only: %i[index show create update destroy] do
          member do
            post :disable
            post :enable
            post :revoke
            post :registration_token
          end
          # A machine belongs to its runner. Revoke: the machine leaves for good
          # (§9.3).
          resources :machines, only: [], controller: "runners/machines" do
            post :revoke, on: :member
          end
        end
        resources :tools, only: %i[index create update destroy]
        resources :mcp_servers, only: %i[index create update destroy] do
          member do
            post :accept_tool_drift
            post :update_connector
          end
        end
        resources :connectors, only: %i[create]
        # `update` edits a hand-written skill only; a registry skill is upstream's
        # content and editing it would silently diverge from the source it names.
        resources :skills, only: %i[index create update destroy] do
          collection do
            # Registering a hand-written SKILL.md, as opposed to installing a
            # registry entry by id — different input, different validation.
            post :manual
          end
        end
        resources :config_items, only: %i[index create update destroy]
        resources :members, only: %i[index create destroy]
        # docs/design/project-teams.md. `leave` is a member taking themselves out.
        resources :teams, only: %i[index create update destroy] do
          delete :leave, on: :member
        end
        resource :settings, only: %i[show update]
        resource :ownership, only: :update
      end
    end
    # The company's own templates (docs/design/company-templates.md); the Workflow
    # Catalog they replaced redirects here.
    resources :templates, only: %i[index destroy]
    get "workflow_catalog", to: redirect { |params, _request| "/company/#{params[:company_slug]}/templates" }
    resources :analytics, only: :index
    resources :assets, only: %i[index]
    resources :pages, only: %i[index] do
      get :open, on: :member
    end
    resources :sessions, only: %i[index show] do
      get :rows, on: :collection
      scope module: :sessions do
        resources :artifacts, only: :index do
          collection do
            post :review
          end
        end
      end
    end
  end

  # Links from before the slug, in chat, e-mail and trackers: each goes on to
  # the same page in its company.
  get "company(/*rest)", to: "unscoped_company_paths#show", format: false, as: nil
end

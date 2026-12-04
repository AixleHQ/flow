# frozen_string_literal: true

module Teams
  # Binding a Microsoft 365 organization to an Aixle company
  # (docs/design/teams-integration.md §6.2). An admin of the company asks for it
  # and gets an approval link; a directory administrator of the organization
  # opens it and signs in with Microsoft. The tenant comes from that sign-in's
  # token, never from a parameter, and one tenant belongs to one company.
  module Connection
    class Refused < StandardError; end

    PROVIDER = "teams"
    APPROVAL_TTL = 7.days
    # Directory roles that can decide which apps an organization uses, by
    # Microsoft's built-in role template id: the same in every tenant, and what a
    # sign-in's `wids` claim lists. Not secrets. Source:
    # https://learn.microsoft.com/entra/identity/role-based-access-control/permissions-reference#all-roles
    ADMIN_ROLES = {
      "62e90394-69f5-4237-9190-012177145e10" => "Global Administrator",
      "e8611ab8-c189-46e8-94e1-60213ab1f814" => "Privileged Role Administrator",
      "158c047a-c907-4556-b7ef-446551a6b5f7" => "Cloud Application Administrator",
      "9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3" => "Application Administrator",
      "69091246-20e8-4a56-aa4d-066075b2a7a8" => "Teams Administrator"
    }.freeze
    FILES_ROLE = "Files.ReadWrite.All"
    # Publishing to an organization's Teams app catalog has no application
    # permission: it is done as the administrator, in their approval sign-in.
    SIGN_IN_SCOPE = "openid profile https://graph.microsoft.com/AppCatalog.ReadWrite.All"
    # Everything the app registration lists, file access included, on one consent
    # screen; Microsoft's consent is all or nothing, so files are the
    # administrator's choice before signing in, not on that screen.
    WITH_FILES_SCOPE = "openid profile https://graph.microsoft.com/.default"

    module_function

    # A pending connection for the company, or for one of its projects, and the
    # link that approves it. The link is shown once; only its digest is kept.
    # Whether the caller may connect for the whole company is the caller's check.
    def start!(company:, user:, project: nil)
      integration = Integration.where(provider: PROVIDER, company: company, project: project, status: "inactive")
                               .find { |candidate| candidate.settings.to_h["tenant_id"].blank? } ||
                    Integration.new(provider: PROVIDER, company: company, project: project, name: "Microsoft Teams")
      integration.assign_attributes(connected_by: user, status: "inactive")
      [ integration, renew_link!(integration) ]
    end

    # A fresh approval link for a connection, waiting or connected — the way back
    # to its approval page, to grant file access later. The old link stops working.
    def renew_link!(integration)
      token = SecureRandom.urlsafe_base64(32)
      integration.update!(settings: integration.settings.to_h.merge(
        "approval_digest" => digest(token), "approval_expires_at" => APPROVAL_TTL.from_now.iso8601
      ))
      token
    end

    def approval_url(token)
      "#{Settings.protocol}://#{Settings.domain}/integrations/teams/approve/#{token}"
    end

    def find_by_token(token)
      return nil if token.blank?

      integration = Integration.where(provider: PROVIDER).find_by("settings->>'approval_digest' = ?", digest(token))
      return nil if integration.nil?
      return nil if Time.zone.parse(integration.settings.to_h["approval_expires_at"].to_s).to_i < Time.current.to_i

      integration
    end

    def authorize_url(integration, with_files: false)
      verifier = SecureRandom.urlsafe_base64(48)
      state = ::Oauth::State.encode(owner_type: "Integration", owner_id: integration.id, user_id: nil, return_to: nil,
                                    code_verifier: verifier, provider: PROVIDER, context: { "files" => with_files })
      query = URI.encode_www_form(
        client_id: Config.app_id, response_type: "code", redirect_uri: redirect_uri, response_mode: "query",
        scope: sign_in_scope(with_files), state: state, prompt: with_files ? "consent" : "select_account",
        code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false),
        code_challenge_method: "S256"
      )
      "#{Config.cloud[:login]}/organizations/oauth2/v2.0/authorize?#{query}"
    end

    def sign_in_scope(with_files) = with_files ? WITH_FILES_SCOPE : SIGN_IN_SCOPE

    def redirect_uri = "#{Settings.protocol}://#{Settings.domain}/integrations/teams/callback"
    def file_access_redirect_uri = "#{Settings.protocol}://#{Settings.domain}/integrations/teams/file_access/callback"

    # Exchanges the sign-in for its ID token and binds the organization it names.
    # The administrator's Graph token, if Microsoft gave one, publishes the Teams
    # app to the organization's catalog; it is used here and not kept.
    def complete!(integration:, code:, code_verifier:, with_files: false)
      claims, graph_token = sign_in_claims(code, code_verifier, sign_in_scope(with_files))
      roles = Array(claims["wids"]) & ADMIN_ROLES.keys
      if roles.empty?
        raise Refused, "#{claims['name'] || 'This account'} is not an administrator of its Microsoft 365 organization. " \
                       "A Global, Privileged Role, Cloud Application, Application or Teams Administrator has to approve."
      end

      bind!(integration, claims, roles)
      Catalog.publish!(integration, graph_token) if graph_token.present?
      confirm_file_access_after_sign_in(integration) if with_files
      integration
    end

    # The grant just made is read back like any other; when Entra has not
    # applied it yet, the approval page still offers the separate consent.
    def confirm_file_access_after_sign_in(integration)
      confirm_file_access!(integration)
    rescue Error => e
      Rails.logger.warn("[Teams::Connection] file access after sign-in for ##{integration.id}: #{e.message}")
    end

    def bind!(integration, claims, roles)
      tenant_id = claims["tid"].to_s
      raise Refused, "Microsoft did not say which organization this is" unless tenant_id.match?(Config::GUID)
      bound = integration.settings.to_h["tenant_id"]
      if bound.present? && bound != tenant_id
        raise Refused, "This connection already serves another Microsoft 365 organization. Sign in with an account of that one."
      end
      if Config.allowed_tenant_ids.any? && Config.allowed_tenant_ids.exclude?(tenant_id)
        raise Refused, "This Aixle installation does not serve that Microsoft 365 organization"
      end

      ActiveRecord::Base.transaction do
        integration.lock!
        bound = integration.settings.to_h["tenant_id"]
        raise Refused, "This connection already serves another Microsoft 365 organization" if bound.present? && bound != tenant_id

        if already_connected?(integration, tenant_id)
          scope = integration.project_id ? "for this project" : "for the whole company"
          raise Refused, "#{integration.company.name} has already connected that Microsoft 365 organization #{scope}"
        end

        integration.update!(status: "active", name: "Microsoft Teams (#{domain_of(claims) || tenant_id})",
                            settings: integration.settings.to_h.merge(
                              "tenant_id" => tenant_id, "tenant_domain" => domain_of(claims),
                              "approved_by" => { "object_id" => claims["oid"], "name" => claims["name"],
                                                 "username" => claims["preferred_username"],
                                                 "roles" => roles.map { |r| ADMIN_ROLES[r] } },
                              "approved_at" => Time.current.iso8601
                            ))
        provision_endpoint(integration, tenant_id)
      end
      integration
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      raise Refused, "That Microsoft 365 organization was being connected at the same moment — approve again"
    end

    # Several companies may connect one organization, and one company may connect
    # it for several of its projects (plus at most one company-wide) — but each
    # scope once: two connections of one scope would hear every message twice
    # (docs/design/shared-chat-workspaces.md §7.2, decision 25 superseded 2026-12-03).
    def already_connected?(integration, tenant_id)
      integration.company.integrations.active.where(provider: "teams").where.not(id: integration.id)
                 .where("settings->>'tenant_id' = ?", tenant_id)
                 .where(project_id: integration.project_id).exists?
    end

    # A second project install of a tenant the company already approved: it needs
    # no fresh Microsoft 365 admin sign-in, because the tenant's consent, catalog
    # and file access are the company's already. `organization` is the tenant the
    # person means, by its domain or its tenant id: a company may have approved
    # several, and the page does not list them, because the list would tell every
    # project which organizations the company works with (the same rule as Azure
    # DevOps, IntegrationsController#azure_devops_props). Binds the new project
    # install to that tenant and returns it; the project's install of that tenant
    # when it has one (so a double-submit reuses rather than stacks); nil when the
    # company has not approved that organization, so a brand-new one still needs
    # its admin (decision 14). Locks the company so two submits cannot both build.
    def reuse_for_project!(project:, user:, organization:)
      company = project.company
      company.with_lock do
        source = approved_install(company, organization)
        next nil if source.nil?

        tenant_id = source.settings.to_h["tenant_id"]
        existing = company.integrations.active.where(provider: PROVIDER, project_id: project.id)
                          .find_by("settings->>'tenant_id' = ?", tenant_id)
        next existing if existing

        integration = Integration.new(provider: PROVIDER, company: company, project: project, connected_by: user,
                                      status: "active", name: source.name,
                                      settings: source.settings.to_h.slice(
                                        "tenant_id", "tenant_domain", "approved_by", "approved_at",
                                        "file_access", "file_access_checked_at"
                                      ))
        integration.save!
        provision_endpoint(integration, tenant_id)
        integration
      end
    end

    # The company's install of an approved tenant this installation serves, named
    # by its domain or its tenant id; nil for any other organization.
    def approved_install(company, organization)
      wanted = organization_key(organization)
      return nil if wanted.empty?

      company.integrations.active.where(provider: PROVIDER).order(:id).find do |candidate|
        settings = candidate.settings.to_h
        tenant_id = settings["tenant_id"].to_s.downcase
        next false if tenant_id.empty?
        next false if Config.allowed_tenant_ids.any? && Config.allowed_tenant_ids.map(&:downcase).exclude?(tenant_id)

        [ tenant_id, settings["tenant_domain"].to_s.downcase ].include?(wanted)
      end
    end

    # "Contoso.com", " https://contoso.com/ " and "megan@contoso.com" all name contoso.com.
    def organization_key(value)
      value.to_s.strip.downcase.delete_prefix("https://").delete_prefix("http://").delete_suffix("/")
           .split("@").last.to_s
    end

    # The tenant's one endpoint. It keeps hearing through the install it already
    # names while that serves the same organization.
    def provision_endpoint(integration, tenant_id)
      endpoint = WebhookEndpoint.find_or_initialize_by(slug: endpoint_slug(tenant_id))
      current = endpoint.chat_install if endpoint.persisted?
      hears = current&.chat_workspace_id.present? && current.chat_workspace_id == integration.chat_workspace_id ? current : integration
      endpoint.assign_attributes(provider: :teams, company: hears.company, project: nil, verification_strategy: :none,
                                 secret: nil, enabled: true,
                                 config: endpoint.config.to_h.merge("integration_id" => hears.id,
                                                                    "chat_workspace_id" => integration.chat_workspace_id))
      endpoint.save!
    end

    # Microsoft's admin-consent page for the file permission; only a directory
    # administrator can complete it, and it grants nothing until one does. The
    # `scope` pins the consent to Microsoft Graph: the v1 `/{tenant}/adminconsent`
    # endpoint, which carries no scope, consents to every resource the app
    # registration lists, so when one registration also backs Azure DevOps the
    # file consent asked for its permissions too and failed in a tenant with no
    # Azure DevOps service principal (AADSTS650052). The v2 `/v2.0/adminconsent`
    # endpoint consents only the resource named here and answers with the same
    # `admin_consent`/`tenant` redirect.
    FILE_ACCESS_CONSENT_SCOPE = "https://graph.microsoft.com/.default"

    def file_access_url(integration)
      state = ::Oauth::State.encode(owner_type: "Integration", owner_id: integration.id, user_id: nil, return_to: nil,
                                    code_verifier: nil, provider: "teams_file_access")
      query = URI.encode_www_form(client_id: Config.app_id, scope: FILE_ACCESS_CONSENT_SCOPE,
                                  redirect_uri: file_access_redirect_uri, state: state)
      "#{Config.cloud[:login]}/#{integration.settings.to_h['tenant_id']}/v2.0/adminconsent?#{query}"
    end

    # Asks Entra what the grant now is. A token's roles are fixed when it is
    # issued, so the cached one is dropped first: it predates the consent.
    def confirm_file_access!(integration)
      tenant_id = integration.settings.to_h["tenant_id"]
      TokenService.forget!(tenant_id)
      roles = JWT.decode(TokenService.graph_token(tenant_id), nil, false).first["roles"]
      granted = Array(roles).include?(FILES_ROLE)
      integration.update!(settings: integration.settings.to_h.merge("file_access" => granted,
                                                                    "file_access_checked_at" => Time.current.iso8601))
      granted
    end

    def endpoint_slug(tenant_id) = "teams-tenant-#{tenant_id}"

    def digest(token) = Digest::SHA256.hexdigest(token.to_s)

    def domain_of(claims) = claims["preferred_username"].to_s.split("@", 2)[1].presence

    # The ID token arrives straight from Entra's token endpoint over TLS, in
    # exchange for a code only this app's credential can redeem, so its claims
    # are Entra's (OpenID Connect Core §3.1.3.7) and are read without a signature
    # check; what is still checked is that it was issued to this app, for a
    # directory, and is current.
    def sign_in_claims(code, code_verifier, scope = SIGN_IN_SCOPE, authority: "organizations")
      url = "#{Config.cloud[:login]}/#{authority}/oauth2/v2.0/token"
      form = { grant_type: "authorization_code", client_id: Config.app_id, code: code.to_s, redirect_uri: redirect_uri,
               scope: scope, code_verifier: code_verifier.to_s }.merge(TokenService.client_authentication(url))
      response = begin
        Faraday.post(url, URI.encode_www_form(form), "Content-Type" => "application/x-www-form-urlencoded")
      rescue Faraday::Error
        raise Refused, "Microsoft could not be reached to finish the sign-in. Try again in a minute."
      end
      body = JSON.parse(response.body.to_s)
      raise Refused, "Microsoft did not complete the sign-in: #{body['error_description'].to_s.lines.first}" unless body["id_token"]

      claims = JWT.decode(body["id_token"], nil, false).first
      raise Refused, "The sign-in was issued to another application" unless claims["aud"] == Config.app_id
      raise Refused, "The sign-in has expired" if claims["exp"].to_i < Time.current.to_i

      [ claims, body["access_token"] ]
    rescue JSON::ParserError
      raise Refused, "Microsoft answered the sign-in with something other than JSON"
    end
  end
end

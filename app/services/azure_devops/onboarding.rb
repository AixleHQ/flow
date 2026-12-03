# frozen_string_literal: true

module AzureDevops
  # Self-service onboarding: a company binds itself to an Azure DevOps
  # organization, proving on the way that it is entitled to.
  #
  # This replaces an operator running a rake task. The operator was never adding
  # information — they were vouching, and a human vouching is both unauditable
  # and the one step that could quietly grant company A access to company B's
  # organization by typing the wrong id. Here the proof is technical: the
  # requester holds a token that can administer the organization, which is the
  # same authority that would have to add our application to it by hand.
  #
  # Two phases, because the user chooses in between:
  #
  #   inspect  → discover the tenant, prove the token administers the
  #              organization, and list the projects it can see
  #   complete → entitle the application in the organization, confirm it can
  #              actually read the chosen projects, and record the binding
  #
  # The personal access token lives for the length of one request. It is never
  # persisted, never logged, and is not what the connection later runs on — that
  # is the service principal.
  class Onboarding
    ENTITLEMENTS_HOST = "https://vsaex.dev.azure.com"
    ENTITLEMENTS_VERSION = "7.1-preview.1"

    # Azure's enum spells Basic as `express`. Anything less cannot read
    # repositories at all, and the resulting error names a missing repository
    # rather than a missing license.
    BASIC_LICENSE = "express"

    Inspection = Struct.new(:organization, :tenant_id, :identity, :projects, :already_bound,
                            keyword_init: true)

    def initialize(company:, actor:, logger: Rails.logger)
      @company = company
      @actor = actor
      @logger = logger
    end

    attr_reader :company, :actor

    # Phase one. Nothing is written and nothing in Azure is changed.
    #
    # A token is required only the FIRST time a company binds an organization.
    # After that the binding itself is the proof — it was established by someone
    # who demonstrated control, and asking a colleague to produce another
    # administrator token just to connect a second project would be theatre.
    def inspect!(organization:, admin: nil)
      tenant = TenantDiscovery.call(organization)
      bound = existing_installation(tenant)
      same_directory!(admin, tenant)

      if bound&.active?
        # A token widens the approved set. Without one this branch could only
        # ever offer what the FIRST connection approved, so a company that later
        # wanted a second Azure project had no way to add it: `complete!` can
        # widen the installation, and nothing ever showed the wider list to
        # choose from.
        if admin
          proof = OwnershipProof.new(organization: organization, admin: admin)
          verified = proof.call

          return Inspection.new(
            organization: tenant.organization, tenant_id: tenant.tenant_id,
            identity: verified.identity, already_bound: true,
            # Everything the administrator can see, not just the approved slice —
            # approving more is the point of having supplied a token.
            projects: proof.projects
          )
        end

        return Inspection.new(
          organization: tenant.organization, tenant_id: tenant.tenant_id,
          identity: nil, already_bound: true,
          # Listed with the APPLICATION's credential, and therefore only what it
          # can actually reach — no administrator involved on this path at all.
          projects: application_projects(bound)
        )
      end

      if admin.nil?
        raise ValidationFailed,
              "Connecting '#{tenant.organization}' for the first time needs someone who can administer it " \
              "to sign in with Microsoft, or their personal access token."
      end

      proof = OwnershipProof.new(organization: organization, admin: admin)
      verified = proof.call

      Inspection.new(
        organization: tenant.organization, tenant_id: tenant.tenant_id,
        identity: verified.identity, projects: proof.projects, already_bound: false
      )
    end

    # Phase two. Everything here is idempotent: re-running it on an organization
    # already bound updates the approved project list rather than duplicating
    # anything.
    def complete!(organization:, project_ids:, admin: nil)
      project_ids = Array(project_ids).map(&:to_s).uniq
      raise ValidationFailed, "Choose at least one Azure project" if project_ids.empty?
      unless project_ids.all? { |id| id.match?(AzureDevopsInstallation::GUID) }
        raise ValidationFailed, "Azure projects are named by their GUIDs"
      end

      tenant = TenantDiscovery.call(organization)
      bound = existing_installation(tenant)
      same_directory!(admin, tenant)

      # Already bound and the projects are already approved: nothing to prove and
      # nothing to change in Azure.
      if bound&.active? && (project_ids - bound.allowed_project_ids).empty?
        return bound
      end

      if admin.nil?
        raise ValidationFailed,
              "Approving new projects for this organization needs an administrator to sign in with Microsoft, " \
              "or their personal access token"
      end

      OwnershipProof.call(organization: organization, admin: admin)

      installation = build_installation(tenant)

      # The application's own object id IN THIS TENANT, which is what the
      # entitlement API takes. It arrives in the token Entra just issued —
      # the `oid` claim — so nobody has to find it in the portal and paste it.
      principal_object_id = service_principal_object_id(installation)

      refusal = entitle!(organization: organization, admin: admin, installation: installation,
                         principal_object_id: principal_object_id, project_ids: project_ids)

      # Spend the token once more, on a permission rather than on a resource:
      # from here the application can create its own Service Hook subscriptions,
      # at connect time and on every later re-test. Creating them WITH this
      # token instead would tie every subscription to one person's continued
      # access — see ServiceHookGrant.
      #
      # Best effort. An organization that refuses it still gets a working
      # connection; its CI gates resolve through the recovery sweep instead of
      # through events, which is slower and not broken.
      grant_service_hook_permission(installation, principal_object_id, admin, project_ids)

      # Prove it worked using the APPLICATION's credential rather than the
      # user's token. Until this passes, the binding would be a promise about
      # access nobody has demonstrated.
      confirm_application_access!(installation, project_ids, refusal: refusal)

      # The projects are approved only now. The early return above treats an
      # approved project as proven, so approving one before Azure confirmed
      # access let the next attempt connect it with no proof and no access.
      installation.update!(allowed_project_ids: installation.allowed_project_ids | project_ids,
                           approved_by: actor, approved_at: installation.approved_at || Time.current,
                           service_principal_object_id: principal_object_id,
                           status: :active, error_code: nil, last_verified_at: Time.current)
      installation
    end

    private

    # A Microsoft sign-in proves control of the directory it came from, so it
    # proves nothing about an organization backed by another one.
    def same_directory!(admin, tenant)
      return unless admin&.sign_in?
      return if admin.tenant_id.to_s.casecmp?(tenant.tenant_id.to_s)

      raise NotAuthorized,
            "You signed in to a different Microsoft directory than the one '#{tenant.organization}' belongs to. " \
            "Sign in with an account in that organization's directory."
    end

    # What the application itself can see, for an organization already bound.
    # Intersected with the approved list, same as everywhere else: Azure's answer
    # alone would offer projects nobody signed off on.
    def application_projects(installation)
      InstallationService.new(company: company).approved_projects(installation)
    rescue Error => e
      @logger.warn("[AzureDevops::Onboarding] listing projects for installation " \
                   "#{installation.id} failed: #{e.code}")
      []
    end

    def existing_installation(tenant)
      AzureDevopsInstallation.find_by(company_id: company.id, tenant_id: tenant.tenant_id,
                                      organization_slug: tenant.organization)
    end

    def build_installation(tenant)
      app = AppConfig.fetch("default")
      app.validate!

      installation = existing_installation(tenant) ||
                     AzureDevopsInstallation.new(company: company, tenant_id: tenant.tenant_id,
                                                 organization_slug: tenant.organization)
      installation.client_id = app.client_id
      installation.app_config_key = "default"
      installation.save!
      installation
    end

    # The `oid` claim of an app-only token is the service principal's object id
    # in the tenant that issued it. Reading it is not token validation — we are
    # the audience and we just obtained it over TLS from Entra — so the
    # signature is not re-checked here.
    def service_principal_object_id(installation)
      token = AppTokenService.new(installation).access_token(force: true).value
      payload = token.split(".")[1].to_s
      claims = JSON.parse(Base64.urlsafe_decode64(payload + ("=" * ((4 - (payload.length % 4)) % 4))))
      oid = claims["oid"].presence
      raise Error.new("Entra issued a token without an oid claim", code: "unexpected_token") if oid.blank?

      oid
    rescue JSON::ParserError, ArgumentError
      raise Error.new("Could not read the application's identity from its token", code: "unexpected_token")
    end

    # Adds the application to the organization with a Basic license and
    # Contributor access to the chosen projects — the same thing an
    # administrator would do by hand under Organization settings → Users.
    #
    # Returns nil when Azure applied it, otherwise Azure's reason. Azure refuses
    # an entitlement with HTTP 200 and `isSuccess: false`, and an application
    # that is already in the organization (another company's binding, an
    # earlier attempt, an administrator adding it by hand) is refused that way
    # and gets none of the project memberships the POST asked for. Those are
    # added to its existing entitlement instead.
    def entitle!(organization:, admin:, installation:, principal_object_id:, project_ids:)
      body = {
        accessLevel: { accountLicenseType: BASIC_LICENSE },
        servicePrincipal: { origin: "aad", originId: principal_object_id, subjectKind: "servicePrincipal" },
        projectEntitlements: project_ids.map do |id|
          { group: { groupType: "projectContributor" }, projectRef: { id: id } }
        end
      }

      response = entitlements_request(:post, organization, "serviceprincipalentitlements",
                                      admin: admin, body: body, content_type: "application/json")

      if response.status != 200
        # Same browser-shaped refusal as in OwnershipProof: a redirect or an HTML
        # body means the token was rejected, not that the request was malformed.
        if (300..399).cover?(response.status) || response.headers["content-type"].to_s.include?("text/html")
          raise NotAuthorized, "That #{admin.describe} is not accepted by '#{organization}'"
        end
        raise NotAuthorized, "That #{admin.describe} cannot add the application to '#{organization}'" if response.status == 403

        raise Error.new("Azure refused to add the application to the organization (#{response.status})",
                        code: "entitlement_failed", status: response.status)
      end

      result = json_object(response)
      return nil unless result["isSuccess"] == false || result.dig("operationResult", "isSuccess") == false

      refusal = azure_errors(result.dig("operationResult", "errors"))
      @logger.warn("[AzureDevops::Onboarding] Azure refused the entitlement in #{organization}: " \
                   "#{refusal || 'no reason given'}")

      member_id = entitlement_id(result) || application_member_id(installation)
      return refusal || "Azure did not say why" if member_id.nil?

      project_refusal = add_project_entitlements(organization, admin, member_id, project_ids)
      return nil if project_refusal.nil?

      @logger.warn("[AzureDevops::Onboarding] Azure refused the project memberships in #{organization}: " \
                   "#{project_refusal}")
      [ refusal, project_refusal ].compact.uniq.join(" ")
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise Error.new("Could not reach Azure DevOps (#{e.class})", code: "azure_unreachable")
    end

    # The JSON Patch form of the same Contributor memberships, on the
    # entitlement the application already has. Returns nil when Azure applied
    # them, otherwise its reason.
    def add_project_entitlements(organization, admin, member_id, project_ids)
      operations = project_ids.map do |id|
        { from: "", op: "add", path: "/projectEntitlements/#{id}",
          value: { group: { groupType: "projectContributor" }, projectRef: { id: id } } }
      end

      response = entitlements_request(:patch, organization,
                                      "serviceprincipalentitlements/#{ERB::Util.url_encode(member_id)}",
                                      admin: admin, body: operations, content_type: "application/json-patch+json")
      if response.status == 403
        return "Your account cannot add members to the chosen projects."
      end
      return "Azure answered #{response.status} when adding the application to the chosen projects." if response.status != 200

      result = json_object(response)
      return nil unless result["isSuccess"] == false

      azure_errors(Array(result["operationResults"]).flat_map { |r| Array(r.is_a?(Hash) ? r["errors"] : nil) }) ||
        "Azure did not add the application to the chosen projects."
    end

    # The id the entitlement API knows the application by: its identity id in
    # this organization, not its Entra object id.
    def entitlement_id(result)
      id = result.dig("operationResult", "servicePrincipalId").presence ||
           result.dig("servicePrincipalEntitlement", "id").presence
      member_guid(id)
    end

    # Asked with the application's own credential, which works exactly when the
    # application is already in the organization — the case that needs it.
    def application_member_id(installation)
      member_guid(application_client(installation)
                    .get("_apis", "connectionData", family: :location).dig("authenticatedUser", "id"))
    rescue Error
      nil
    end

    def member_guid(id)
      id = id.to_s
      id if id.match?(AzureDevopsInstallation::GUID) && !id.match?(/\A[0-]+\z/)
    end

    # Azure's `errors` are `{ key: <code>, value: <message> }` pairs. Trimmed,
    # because the message reaches the browser.
    def azure_errors(errors)
      messages = Array(errors).filter_map { |e| e["value"].presence&.to_s if e.is_a?(Hash) }.uniq
      messages.join(" ").squish.truncate(400).presence
    end

    def json_object(response)
      body = JSON.parse(response.body.to_s)
      body.is_a?(Hash) ? body : {}
    rescue JSON::ParserError
      {}
    end

    def entitlements_request(method, organization, path, admin:, body:, content_type:)
      headers = { "Authorization" => admin.authorization, "Content-Type" => content_type }
      Faraday.new(url: ENTITLEMENTS_HOST) { |f| transport(f) }
             .run_request(method, "/#{ERB::Util.url_encode(organization)}/_apis/#{path}", body.to_json, headers) do |req|
        req.params["api-version"] = ENTITLEMENTS_VERSION
      end
    end

    def grant_service_hook_permission(installation, principal_object_id, admin, project_ids)
      ServiceHookGrant.new(
        organization: installation.organization_slug,
        admin: admin,
        tenant_id: installation.tenant_id,
        principal_object_id: principal_object_id
      ).call(project_ids)
    rescue Error => e
      @logger.warn("[AzureDevops::Onboarding] Service Hooks permission not granted for " \
                   "#{installation.organization_slug}: #{e.code}")
    end

    def confirm_application_access!(installation, project_ids, refusal:)
      visible, = application_client(installation)
                 .paginate("_apis", "projects", family: :core, limit: 200, params: { "$top" => 100 })
      missing = project_ids - visible.map { |p| p["id"] }
      return if missing.empty?

      by_hand = "an administrator of #{missing.size == 1 ? 'that project' : 'those projects'} can add the " \
                "Aixle application to the project's Contributors group in Azure DevOps (Project settings → " \
                "Permissions → Contributors), then connect again."

      if refusal
        raise Error.new(
          "Azure did not give the application access to #{missing.size} of the chosen projects: " \
          "#{refusal.delete_suffix('.')}. Instead, #{by_hand}",
          code: "entitlement_refused"
        )
      end

      # Azure said yes, and entitlement is not instant in every organization.
      raise Error.new(
        "The application was added to '#{installation.organization_slug}' but cannot read " \
        "#{missing.size} of the chosen projects yet. Azure sometimes takes a moment — connect again in a " \
        "minute. If it still cannot, #{by_hand}",
        code: "entitlement_not_effective"
      )
    end

    def application_client(installation)
      credential = CredentialProvider::Resolved.new(
        integration: nil, installation: installation, mode: :service_principal,
        organization: installation.organization_slug, project_id: nil,
        token_service: AppTokenService.new(installation)
      )
      Client.new(credential: credential, organization: installation.organization_slug)
    end

    def transport(faraday)
      faraday.options.open_timeout = AppConfig.open_timeout
      faraday.options.timeout = AppConfig.read_timeout
      faraday.adapter Faraday.default_adapter
    end
  end
end

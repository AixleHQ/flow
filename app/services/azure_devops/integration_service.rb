# frozen_string_literal: true

module AzureDevops
  # Creates, tests, repairs and disconnects the PROJECT connection — the record
  # that says "this Aixle project works against this one Azure project".
  #
  # Mirrors Github::IntegrationService's shape (build, verify, persist with a
  # status) so the integrations page needs no special case, but the verification
  # is different in kind: GitHub verifies an installation the user just
  # authorized, while here the application's access was established out of band
  # and what needs proving is that the SELECTED PROJECT is reachable and
  # approved.
  class IntegrationService
    # Everything a connection may be permitted to do.
    #
    # There is no push capability. Git pushes with the token it clones with, and
    # the credential helper cannot tell a fetch from a push, so only the
    # identity's Azure permissions (Contribute, Create branch) can stop a push.
    ALL_CAPABILITIES = %w[
      repositories.read
      pull_requests.write pull_request_threads.write
      work_items.read work_items.write
      pull_requests.complete builds.read
    ].freeze

    # What a new connection gets: everything, including completing pull
    # requests. Merging is part of the delivery cycle an agent is here to run,
    # and an integration that can open a pull request but never land it leaves
    # the last step to a human for no security gain — Azure's branch policies
    # are what actually decide whether a merge is allowed, `bypassPolicy` is
    # never sent, and the completion guard still refuses if the source branch
    # moved since the caller read it.
    #
    # Unticking it remains a real switch: the request is then not sent at all.
    DEFAULT_CAPABILITIES = ALL_CAPABILITIES

    # Capability lists arrive from the browser and land in `settings`, which
    # IntegrationResource serializes whole — so an unrecognized entry would be
    # persisted and echoed back to every viewer. Intersecting here rather than in
    # the controller means every caller gets it, not just the one door.
    #
    # `nil` means "the caller did not say" and takes the defaults; an explicit
    # empty list means "nothing", which is a connection that can be attached and
    # can do nothing until it is edited.
    def self.sanitize_capabilities(requested)
      return DEFAULT_CAPABILITIES if requested.nil?

      Array(requested).map(&:to_s) & ALL_CAPABILITIES
    end

    class ConfigurationError < StandardError; end

    def initialize(company:, connected_by:, project:)
      @company = company
      @connected_by = connected_by
      @project = project
    end

    attr_reader :company, :connected_by, :project

    # Service-principal mode: bind an already-approved installation to one
    # Azure project. The project id arrives from the browser, so it is checked
    # against the approved scope and then against Azure itself — never trusted.
    # `azure_project_ids` is a list because a connection covers as many of the
    # organization's projects as the company approved and the connector chose —
    # the same shape as a GitHub App installation covering several repositories.
    def create_with_installation(installation_id:, azure_project_ids:, azure_project_names: {},
                                 enabled_capabilities: nil)
      installation = AzureDevopsInstallation.find_by(id: installation_id, company_id: company.id)
      raise ConfigurationError, "No approved Azure organization installation for this company" if installation.nil?
      raise ConfigurationError, "The Azure organization installation is disabled" unless installation.active?

      ids = Array(azure_project_ids).map(&:to_s).reject(&:blank?).uniq
      raise ConfigurationError, "Choose at least one Azure project" if ids.empty?

      outside = ids.reject { |id| installation.approved_project?(id) }
      if outside.any?
        raise ConfigurationError,
              "#{outside.size} of the chosen Azure projects are not in the approved scope for this organization"
      end

      integration = build_integration(
        installation: installation,
        settings: {
          "auth_mode" => "service_principal",
          "organization_slug" => installation.organization_slug,
          "organization_id" => installation.organization_id,
          "tenant_id" => installation.tenant_id,
          "client_id" => installation.client_id,
          "service_principal_object_id" => installation.service_principal_object_id,
          "azure_project_ids" => ids,
          "azure_project_names" => self.class.sanitize_project_names(azure_project_names, ids),
          "enabled_capabilities" => self.class.sanitize_capabilities(enabled_capabilities)
        }
      )

      activate(integration)
    end

    # Names are display only, and they arrive from the browser — so they are
    # intersected with the ids that were actually approved, exactly like
    # capabilities, rather than persisted as sent.
    def self.sanitize_project_names(names, ids)
      return {} unless names.respond_to?(:to_h)

      names.to_h.filter_map do |id, name|
        next unless ids.include?(id.to_s)

        [ id.to_s, name.to_s.truncate(200) ]
      end.to_h
    end

    # PAT mode. A different identity: operations act as the token's owner and
    # carry that person's upstream permissions, so it is labelled separately
    # everywhere and is never selected automatically when app setup fails.
    def create_with_pat(organization_slug:, azure_project_ids:, personal_access_token:,
                        azure_project_names: {}, enabled_capabilities: nil)
      raise ConfigurationError, "PAT mode is not enabled on this deployment" unless AppConfig.pat_mode_enabled?
      raise ConfigurationError, "A personal access token is required" if personal_access_token.blank?

      integration = build_integration(
        installation: nil,
        settings: {
          "auth_mode" => "pat",
          "organization_slug" => organization_slug.to_s.strip,
          "azure_project_ids" => (ids = Array(azure_project_ids).map(&:to_s).reject(&:blank?).uniq),
          "azure_project_names" => self.class.sanitize_project_names(azure_project_names, ids),
          "enabled_capabilities" => self.class.sanitize_capabilities(enabled_capabilities)
        }
      )
      integration.credentials_data = { "personal_access_token" => personal_access_token.to_s }

      activate(integration)
    end

    # Re-verify an existing connection without touching its id or repository
    # attachments, and without replacing a working credential when the check
    # fails. In Azure, `test` changes nothing but this connection's own Service
    # Hooks.
    def test(integration)
      project_info = verify_selected_project!(integration)
      apply_verified(integration, project_info)
      # Also the check-and-repair path for Service Hooks. They are provisioned
      # once, at connect time (or when a Boards trigger is enabled), and
      # best-effort — so a connection made while webhooks were switched off,
      # while this identity could not yet create them, or whose hooks were
      # deleted in Azure, would otherwise never get them back: CI gates would
      # fall back to the five-minute sweep and Boards triggers would never fire.
      # `ensure_all!` is idempotent, and so is the tracker provisioning after it.
      hooks = provision_subscriptions(integration, check: true)
      Trackers::Provisioning.ensure_for!(integration)
      permissions = check_permissions(integration)
      message = verified_message(integration, hooks)
      message = "#{message}. Missing permissions: #{permissions.summary}" if permissions && !permissions.ok?
      { status: :active, project: project_info, service_hooks: hooks, permissions: permissions&.to_h,
        message: message,
        warning: (hooks.present? && hooks[:undelivered] != []) || (permissions.present? && !permissions.ok?) }
    rescue Error => e
      record_error(integration, e.code) unless e.transient?
      # The message goes to the caller, which puts it in a flash — not into
      # `settings`, which reaches every viewer of the integrations page.
      { status: :error, error: e.code, message: e.message }
    end

    # PAT replacement. The new token is verified BEFORE it replaces the old one:
    # a failed rotation must leave a working connection working.
    def replace_pat(integration, personal_access_token:)
      raise ConfigurationError, "This connection does not use a personal access token" unless integration.azure_pat?
      raise ConfigurationError, "A personal access token is required" if personal_access_token.blank?

      candidate = integration.dup
      candidate.credentials_data = { "personal_access_token" => personal_access_token.to_s }
      verify_selected_project!(candidate)

      integration.credentials_data = { "personal_access_token" => personal_access_token.to_s }
      integration.status = :active
      integration.settings = integration.settings.to_h
                                        .merge("last_verified_at" => Time.current.iso8601)
                                        .except("error", "error_message")
      integration.save!
      integration
    end

    # The Azure projects a connection's edit dialog offers. In app mode, the ones
    # the company approved that the application can reach: anything else needs
    # an administrator again (Onboarding#complete!). With a personal access
    # token, the ones the token can see — its owner's access is the boundary.
    def available_projects(integration)
      if integration.azure_service_principal?
        installation = integration.azure_devops_installation
        raise ConfigurationError, "The Azure organization installation is disabled" unless installation&.active?

        return InstallationService.new(company: company).approved_projects(installation).map { |p| p.slice(:id, :name) }
      end

      client, = CredentialProvider.client_for(integration, allow_inactive: true,
                                                           project_id: integration.azure_project_ids.first)
      projects, = client.paginate("_apis", "projects", family: :core, limit: 200, params: { "$top" => 100 })
      projects.map { |p| { id: p["id"], name: p["name"] } }
    end

    # Points a connection at a different set of Azure projects in place: its id,
    # repositories, capabilities and credential stay. An added project is held
    # to what connecting holds it to — approved for the organization in app
    # mode, readable through this connection in either mode. A removed project
    # is refused while something of this connection still lives in it, because
    # a repository there would fail every later call and save.
    #
    # Returns what changed and, when projects were added, how their Service
    # Hooks went.
    def update_projects(integration, azure_project_ids:)
      ids = Array(azure_project_ids).map(&:to_s).reject(&:blank?).uniq
      raise ConfigurationError, "Choose at least one Azure project" if ids.empty?

      current = integration.azure_project_ids
      added = ids - current
      removed = current - ids
      return { added: [], removed: [] } if added.empty? && removed.empty?

      approved!(integration, added)
      not_in_use!(integration, removed)
      names = verify_added_projects!(integration, ids, added)

      # Before the list changes: deleting a hook in Azure needs a credential
      # for its project, and the connection stops covering it below.
      release_service_hooks(integration, removed)

      integration.settings = integration.settings.to_h.except("azure_project_id", "azure_project_name").merge(
        "azure_project_ids" => ids,
        "azure_project_names" => integration.azure_project_names.slice(*ids).merge(names)
      )
      integration.name = connection_name(integration)
      integration.save!

      sync_trackers(integration, added: added, removed: removed)
      hooks = provision_subscriptions(integration) if added.any?
      { added: added, removed: removed, service_hooks: hooks }
    end

    private

    def approved!(integration, added)
      return unless integration.azure_service_principal? && added.any?

      installation = integration.azure_devops_installation
      raise ConfigurationError, "The Azure organization installation is disabled" unless installation&.active?

      outside = added.reject { |id| installation.approved_project?(id) }
      return if outside.empty?

      how = if installation.federated?
              "Your Azure DevOps administrator runs the setup script for them, and then your app's projects are " \
              "listed and approved here."
      else
              "An administrator of the organization approves them by signing in with Microsoft, or with their " \
              "personal access token."
      end
      raise ConfigurationError,
            "#{outside.size} of the chosen Azure projects #{outside.one? ? 'is' : 'are'} not approved for " \
            "#{installation.organization_slug} yet. #{how}"
    end

    # What still lives in a project being removed, named so the person knows
    # what to remove first: this connection's repositories there (and the
    # workflows using them), and the enabled Boards triggers on its tracker.
    def not_in_use!(integration, removed)
      return if removed.empty?

      names = integration.azure_project_names
      problems = removed.filter_map do |project_id|
        uses = project_uses(integration, project_id)
        "#{names[project_id].presence || project_id} is still used by #{uses.to_sentence}" if uses.any?
      end
      return if problems.empty?

      raise ConfigurationError, "#{problems.join('; ')}. Remove those first, then the project."
    end

    def project_uses(integration, project_id)
      repositories = Repository.where(integration_id: integration.id, external_project_id: project_id).to_a
      repository_ids = repositories.map(&:id)
      steps = StepResourceLink.where(repository_id: repository_ids).select(:step_id)
      workflows = Workflow.active.where(id: WorkflowResourceLink.where(repository_id: repository_ids).select(:workflow_id))
                          .or(Workflow.active.where(id: Step.where(id: steps).select(:workflow_id)))
                          .distinct.order(:name).pluck(:name)
      trackers = integration.project_trackers.where(external_scope_id: project_id).select(:id)
      triggered = Workflow.where(id: TriggerBinding.where(enabled: true, project_tracker_id: trackers).select(:workflow_id))
                          .distinct.order(:name).pluck(:name)

      uses = []
      if repositories.any?
        uses << "#{'repository'.pluralize(repositories.size)} #{repositories.map(&:display_name).sort.join(', ')}"
      end
      uses << "#{'workflow'.pluralize(workflows.size)} #{workflows.join(', ')}" if workflows.any?
      uses << "the Boards triggers of #{triggered.join(', ')}" if triggered.any?
      uses
    end

    # Each added project read through this connection's own credential, the
    # check connecting makes. Projects it already covers are not re-read: one
    # that has since become unreachable is exactly the one someone may be
    # trying to remove.
    def verify_added_projects!(integration, ids, added)
      return {} if added.empty?

      candidate = integration.dup
      candidate.settings = integration.settings.to_h.merge("azure_project_ids" => ids)
      added.to_h do |project_id|
        client, = CredentialProvider.client_for(candidate, allow_inactive: true, project_id: project_id)
        payload = client.get("_apis", "projects", project_id, family: :core)
        if payload["id"].present? && payload["id"] != project_id
          raise ValidationFailed, "Azure returned a different project than the one selected"
        end

        [ project_id, payload["name"].to_s.truncate(200) ]
      end
    rescue Error => e
      raise ConfigurationError, "Azure refused a project being added: #{e.message}"
    end

    # The local rows go as well: a row left behind would read as an existing
    # hook if the project were added again, and none would be created.
    def release_service_hooks(integration, removed)
      return if removed.empty?

      rows = integration.azure_devops_subscriptions.where(azure_project_id: removed)
      hooks = rows.where.not(azure_subscription_id: nil).pluck(:azure_subscription_id, :azure_project_id)
      SubscriptionService.new(integration).release(hooks) if hooks.any?
      rows.destroy_all
    end

    # A removed project's tracker is detached, as a person would detach it, so
    # what referenced it keeps a target; adding the project back attaches it
    # again rather than leaving the project without its board.
    def sync_trackers(integration, added:, removed:)
      integration.project_trackers.attached.where(external_scope_id: removed).find_each(&:detach!)
      Trackers::Provisioning.ensure_for!(integration) if added.any?
    end

    # The organization, and the project when there is one; several are listed
    # on the connection's row.
    def connection_name(integration)
      organization = integration.azure_organization_slug
      ids = integration.azure_project_ids
      return "#{organization}/#{integration.azure_project_names[ids.first].presence || ids.first}" if ids.one?

      "#{organization} (#{ids.size} projects)"
    end

    def build_integration(installation:, settings:)
      integration = company.integrations.new(
        provider: :azure_devops,
        connected_by: connected_by,
        project: project,
        status: :inactive,
        azure_devops_installation: installation,
        settings: settings
      )
      integration.name = settings["organization_slug"].presence || "Azure DevOps"
      integration
    end

    def activate(integration)
      info = verify_selected_project!(integration)
      apply_verified(integration, info)
      provision_subscriptions(integration)
      Trackers::Provisioning.ensure_for!(integration)
      integration
    rescue Error => e
      # Persist the failure so the card can explain it, but keep the connection
      # inactive: a row that looks connected and cannot reach Azure is worse
      # than a visible error.
      integration.name = integration.name.presence || "Azure DevOps (unverified)"
      record_error(integration, e.code)
      raise ConfigurationError, e.message
    end

    # A successful verification CLEARS the recorded error. Without this a
    # connection that failed once and was then repaired keeps shipping the old
    # error code to the browser while reporting itself active.
    def apply_verified(integration, info)
      integration.settings = integration.settings.to_h.merge(
        "azure_project_names" => info[:names],
        "identity_display_name" => info[:identity_display_name],
        "last_verified_at" => Time.current.iso8601
      ).compact.except("error", "error_message")
      integration.name = connection_name(integration)
      integration.status = :active
      integration.save!
    end

    # Service Hooks, best effort and after the connection is already active.
    # Creating them needs organization-level permission this connection may not
    # have, and everything on demand works without them — so a failure is logged
    # and the subscription row carries its own error, rather than failing a
    # connection that is otherwise fine. Testing the connection retries it,
    # after `check` has asked Azure which of them still exist.
    #
    # The `workitem.*` hooks are wanted once a Boards trigger waits for this
    # connection's trackers; enabling the trigger creates them too
    # (Trackers::EnsureEventDeliveryJob), but a trigger for any tracker may
    # predate the connection.
    #
    # Returns nil when no hooks can exist here, else the event types wanted and
    # which of them are not delivering (nil when that could not be found out).
    def provision_subscriptions(integration, check: false)
      return unless AppConfig.webhooks_enabled?

      event_types = AzureDevopsSubscription::GATE_EVENT_TYPES
      event_types += AzureDevopsSubscription::TRACKER_EVENT_TYPES if tracker_events_awaited?(integration)
      event_types += AzureDevopsSubscription::PULL_REQUEST_EVENT_TYPES if pull_request_events_awaited?(integration)
      service = SubscriptionService.new(integration)
      service.refresh_status! if check
      service.ensure_all!(event_types: event_types)
      { event_types: event_types, undelivered: service.undelivered(event_types) }
    rescue StandardError => e
      Rails.logger.warn("[AzureDevops::IntegrationService] subscription setup skipped for " \
                        "integration #{integration.id}: #{e.class}: #{e.message}")
      { event_types: event_types, undelivered: nil }
    end

    # What a customer-owned app can actually do in each selected project, so that
    # permissions an administrator later removed show up as a warning on the
    # connection instead of as a failed tool call. Only for such an app: the
    # shared one is entitled by Aixle itself. Never fails the test; a check that
    # could not run says nothing.
    def check_permissions(integration)
      return nil unless integration.azure_devops_installation&.federated?

      client, = CredentialProvider.client_for(integration, allow_inactive: true,
                                                          project_id: integration.azure_project_ids.first)
      names = integration.azure_project_names
      projects = integration.azure_project_ids.map { |id| { id: id, name: names[id] } }
      PermissionCheck.new(client: client).call(projects)
    rescue Error => e
      Rails.logger.warn("[AzureDevops::IntegrationService] permission check skipped for " \
                        "integration #{integration.id}: #{e.code}")
      nil
    end

    def tracker_events_awaited?(integration)
      TriggerBinding.active.where(project_id: integration.project_id, event_type: Trackers::EventPipeline::EVENT_TYPES)
                    .where(project_tracker_id: [ nil, *integration.project_trackers.ids ]).exists?
    end

    def pull_request_events_awaited?(integration)
      repositories = Repository.where(integration_id: integration.id)
      TriggerBinding.active.where(event_type: PullRequests::EventPipeline::EVENT_TYPES, project_id: repositories.select(:scope_id))
                    .where(repository_id: [ nil, *repositories.ids ]).exists?
    end

    def verified_message(integration, hooks)
      return "Connection verified. Azure cannot reach this deployment, so it has no Service Hooks" if hooks.nil?
      return "Connection verified, but its Service Hooks could not be checked" if hooks[:undelivered].nil?

      if hooks[:undelivered].empty?
        kinds = [ "CI" ]
        kinds << "Boards" if hooks[:event_types].intersect?(AzureDevopsSubscription::TRACKER_EVENT_TYPES)
        kinds << "pull request" if hooks[:event_types].intersect?(AzureDevopsSubscription::PULL_REQUEST_EVENT_TYPES)
        return "Connection verified. Service Hooks are in place for #{kinds.to_sentence} events"
      end

      names = integration.azure_project_names
      failing = hooks[:undelivered].group_by { |hook| hook.values_at(:project_id, :reason) }.map do |(project_id, reason), group|
        "#{group.pluck(:event_type).join(', ')} in #{names[project_id].presence || project_id} (#{reason})"
      end
      "Connection verified, but these Service Hooks are not delivering: #{failing.join('; ')}"
    end

    # The one check that matters at connect time: the selected project must be
    # readable through this exact connection. A token that Entra issued proves
    # the app authenticated, not that this project exists or is permitted.
    def verify_selected_project!(integration)
      # allow_inactive: this IS the check that decides whether the connection
      # becomes active. Requiring active here would make a new connection
      # unverifiable and a repair impossible once one had errored.
      project_ids = integration.azure_project_ids
      raise ConfigurationError, "No Azure project selected" if project_ids.empty?

      names = {}
      resolved = nil
      project_ids.each do |project_id|
        client, resolved = CredentialProvider.client_for(integration, allow_inactive: true,
                                                         project_id: project_id)
        payload = client.get("_apis", "projects", project_id, family: :core)

        # Azure answering about a DIFFERENT project than the one asked for would
        # mean the id was resolved by name somewhere; refuse rather than record it.
        if payload["id"].present? && payload["id"] != project_id
          raise ValidationFailed, "Azure returned a different project than the one selected"
        end

        names[project_id] = payload["name"]
      end

      # EVERY selected project has to be readable, not just one: a connection
      # that half works is a connection whose failures arrive later, on a tool
      # call, with nothing pointing at the cause.
      { names: names, identity_display_name: identity_name(resolved) }
    end

    # Best-effort: who Azure thinks we are, for the connection card. A failure
    # here is cosmetic and must not fail the connection.
    def identity_name(resolved)
      return nil unless resolved.service_principal?
      return "Your Entra app (#{resolved.installation.client_id.to_s.first(8)}…)" if resolved.installation&.federated?

      "Aixle (#{resolved.installation.client_id.to_s.first(8)}…)"
    rescue StandardError
      nil
    end

    # Only the adapter's own stable CODE is recorded. IntegrationResource
    # serializes `settings` to the browser whole and says so in its own comment:
    # raw provider errors do not belong there, and Azure's envelope text can
    # name identities, policies and project structure.
    #
    # Saved WITHOUT validation on purpose. The commonest way to land here is a
    # connection whose Azure project has left the installation's approved scope
    # — which is exactly what `azure_devops_connection_is_scoped` rejects — so
    # `save!` would raise out of the error handler and turn a reportable failure
    # into a 500.
    def record_error(integration, code = nil)
      integration.status = :error
      integration.settings = integration.settings.to_h.merge("error" => code).compact
      return if integration.save(validate: false)

      Rails.logger.error("[AzureDevops::IntegrationService] could not record the failure on " \
                         "integration #{integration.id}")
    end
  end
end

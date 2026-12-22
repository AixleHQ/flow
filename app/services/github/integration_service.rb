# frozen_string_literal: true

module Github
  class IntegrationService
    # An installation token is narrowed to at most this many repositories.
    MAX_SCOPED_REPOSITORIES = 500
    ScopeRefused = Class.new(StandardError)

    class ConfigurationError < StandardError; end
    class AuthenticationError < StandardError; end

    def initialize(company:, connected_by:, project:)
      @company = company
      @connected_by = connected_by
      @project = project
    end

    # The id arrives on GitHub's own post-install redirect, with our signed
    # state (GithubSetupController). Where the App's OAuth credentials are
    # configured, it connects only an installation the person completing the
    # install can see: the App's JWT can read every installation, so its
    # existence proves nothing about who installed it. `ownership` replaces the
    # code when the person's installations were already listed.
    def create(installation_id:, oauth_code: nil, ownership: nil)
      ownership ||= Github::InstallationOwnership.new(code: oauth_code)
      if Github::InstallationOwnership.enforced? && !ownership.includes?(installation_id)
        return refused("Could not confirm you have access to this GitHub installation")
      end

      integration = Integration.find_or_build_github_for_installation(
        company: @company, connected_by: @connected_by, project: @project, installation_id: installation_id
      )
      integration.status = :inactive
      integration.credentials_data = { installation_id: installation_id.to_s }
      previous_scope = integration.github_repository_scope

      begin
        info = Github::TokenService.new(integration).verify_installation
        integration.name = info[:account_login]
        integration.settings = integration.settings.to_h.slice("github_projects").merge(
          auth_mode: "app",
          # Kept separately from `name`, which is a display label: Repository
          # checks the owner of every attached repo against this login, because
          # a clone token is scoped by repo NAME within this account.
          account_login: info[:account_login],
          account_type: info[:account_type],
          target_type: info[:target_type],
          app_permissions: info[:permissions]
        ).stringify_keys
        scope = repository_scope(integration, ownership, installation_id)
        integration.settings = integration.settings.merge("repository_scope" => scope) if scope
        integration.status = :active
      rescue ScopeRefused => e
        return refused(e.message)
      rescue Github::InstallationOwnership::Error
        return refused("Could not confirm which repositories of this GitHub installation you can reach")
      rescue Github::TokenService::ConfigurationError, Github::TokenService::AuthenticationError => e
        # GitHub not answering says nothing about a connection that already works: the
        # row keeps its status and settings, and only the record handed back says why.
        if e.is_a?(Github::TokenService::UnavailableError) && integration.persisted?
          integration.reload
          integration.status = :error
          integration.settings = integration.settings.to_h.merge("error" => e.message)
          return integration
        end

        integration.name = "GitHub (unverified)" if integration.name.blank?
        integration.status = :error
        # The scope outlives a failed re-link: #test repairs this row in place,
        # and would otherwise bring it back covering the whole installation.
        integration.settings = { auth_mode: "app", error: e.message, repository_scope: previous_scope }.compact
      end

      integration.save
      integration
    end

    # The developer path: a personal access token instead of an App
    # installation, for a deployment where no GitHub App exists or nobody can
    # install one.
    #
    # Unlike the App path, a token that does not verify is NOT persisted. An
    # unverified installation is worth keeping — the row holds the
    # installation id and repairs when the deployment's App config is fixed —
    # but an unverified token repairs by being pasted again, so a saved row
    # would only be litter with a dead secret in it. The caller reads
    # `settings["error"]` off the unsaved record to show why.
    def create_with_pat(personal_access_token:)
      integration = Integration.find_or_build_github_for_pat(
        company: @company,
        connected_by: @connected_by,
        project: @project
      )
      previous_credentials = integration.persisted? ? integration.credentials : nil
      integration.credentials_data = { personal_access_token: personal_access_token.to_s }
      # Before the token service is built, not after: `auth_mode` is what tells
      # it which credential shape this is, and without it a fresh record is
      # taken for an App installation and refused for having no installation id.
      integration.settings = integration.settings.to_h.merge("auth_mode" => "pat")

      begin
        info = Github::TokenService.new(integration).verify_token
      rescue Github::TokenService::ConfigurationError, Github::TokenService::AuthenticationError => e
        # A failed re-connect must not take the working connection down with
        # it: put the token that was there back and save nothing, so the
        # persisted row keeps the credential and the status it had.
        #
        # The record handed back is marked failed IN MEMORY only. That is what
        # the caller reports on — a re-connect that was rejected must not read
        # back as "connected" just because the row it targeted is still active
        # from last time.
        integration.credentials = previous_credentials
        integration.name = "GitHub (unverified)" if integration.name.blank?
        integration.status = :error
        integration.settings = integration.settings.to_h.merge("error" => e.message)
        return integration
      end

      integration.name = info[:account_login]
      integration.settings = {
        auth_mode: "pat",
        account_login: info[:account_login],
        account_type: info[:account_type],
        # Non-secret, and the one thing a "why can't it see my repo" answer
        # needs. nil for a fine-grained token, whose permissions GitHub does
        # not report on this endpoint.
        token_scopes: info[:scopes]
      }.compact
      integration.status = :active
      integration.save
      integration
    end

    # A working connection is repaired in place, keeping its repositories. A
    # GitHub outage leaves the status alone: it says nothing about the credential.
    def test(integration)
      token_service = Github::TokenService.new(integration)
      info = integration.github_pat? ? token_service.verify_token : token_service.verify_installation
      if info[:suspended_at].present?
        return failed(integration, InstallationEvents::SUSPENDED, "installation_state" => "suspended")
      end

      integration.update!(name: info[:account_login], status: :active, settings: verified_settings(integration, info))
      { status: :active }
    rescue Github::TokenService::UnavailableError => e
      { status: :error, message: e.message }
    rescue Github::TokenService::ConfigurationError, Github::TokenService::AuthenticationError => e
      failed(integration, e.message)
    rescue ActiveRecord::RecordInvalid => e
      failed(integration, e.record.errors.full_messages.to_sentence)
    end

    # The organization's GitHub projects, for the picker on the connection.
    def available_projects(integration)
      api = projects_api!(integration)
      project_permissions!(integration)
      api.projects(integration.github_account_login).reject { |p| p[:closed] }
    end

    # The projects the connection covers: each becomes a tracker of this
    # project, and one no longer chosen is detached. Every project must have its
    # Status field, which is what the board's columns are.
    def configure_projects(integration, project_ids:)
      ids = Array(project_ids).map(&:to_s).compact_blank.uniq
      api = projects_api!(integration)
      project_permissions!(integration) if ids.any?
      previous = Array(integration.settings.to_h["github_projects"]).index_by { |p| p["id"] }
      chosen = ids.map do |id|
        field = previous.dig(id, "status_field").presence || Trackers::Github::Provider::DEFAULT_STATUS_FIELD
        project = api.project(id, field: field)
        raise ConfigurationError, "#{project[:title]} belongs to another account" unless project[:owner].to_s.casecmp?(integration.github_account_login.to_s)
        raise ConfigurationError, "#{project[:title]} has no single-select field named #{field}" unless project[:field]

        { "id" => project[:id], "number" => project[:number], "title" => project[:title], "url" => project[:url], "status_field" => field }
      end

      integration.update!(settings: integration.settings.to_h.merge("github_projects" => chosen))
      Trackers::Provisioning.ensure_for!(integration)
      integration.project_trackers.attached.where.not(external_scope_id: chosen.pluck("id")).find_each(&:detach!)
      Trackers::Provider.for(integration).ensure_event_delivery! if chosen.any?
      integration
    end

    PROJECT_PERMISSIONS = { "organization_projects" => %w[write admin], "issues" => %w[write] }.freeze

    private

    # Asked of GitHub, not read from what was recorded: an installation without
    # the Projects permission lists no projects at all rather than refusing, so
    # an empty picker would not say why. Recorded as it stands.
    def project_permissions!(integration)
      permissions = Github::TokenService.new(integration).verify_installation[:permissions].to_h.transform_keys(&:to_s)
      integration.update_columns(settings: integration.settings.to_h.merge("app_permissions" => permissions), updated_at: Time.current)
      return if PROJECT_PERMISSIONS.all? { |name, levels| levels.include?(permissions[name].to_s) }

      raise ConfigurationError, "The GitHub App has not been granted the Projects and Issues permissions on " \
                                "#{integration.github_account_login} yet. An organization owner approves them in the " \
                                "installation's settings on GitHub."
    rescue Github::TokenService::ConfigurationError, Github::TokenService::AuthenticationError => e
      raise ConfigurationError, e.message
    end

    def projects_api!(integration)
      unless integration.github_app? && integration.settings.to_h["account_type"] == "Organization"
        raise ConfigurationError, "GitHub Projects need the GitHub App installed on an organization"
      end

      Github::ProjectsApi.for(integration)
    end

    def failed(integration, message, extra = {})
      integration.update_columns(status: "error", updated_at: Time.current,
                                 settings: integration.settings.to_h.merge(extra).merge("error" => message))
      { status: :error, message: message }
    end

    def verified_settings(integration, info)
      integration.settings.to_h.except("error", "installation_state", "token_scopes").merge(
        "account_login" => info[:account_login], "account_type" => info[:account_type],
        "target_type" => info[:target_type], "token_scopes" => info[:scopes], "app_permissions" => info[:permissions]
      ).compact
    end

    # Seeing an installation proves the person can reach something in it, not
    # all of it. Someone who reaches only part of it links a connection that
    # covers that part; nil when they reach every repository, so that
    # repositories added to the installation later are covered too.
    def repository_scope(integration, ownership, installation_id)
      return nil unless Github::InstallationOwnership.enforced?

      reachable = ownership.repositories(installation_id)
      return nil if reachable.size >= installation_repository_count(integration)
      raise ScopeRefused, "You cannot reach any repository of this GitHub installation" if reachable.empty?
      if reachable.size > MAX_SCOPED_REPOSITORIES
        raise ScopeRefused, "You reach only part of this GitHub installation, and more than #{MAX_SCOPED_REPOSITORIES} " \
                            "repositories of it. Ask an owner of the GitHub organization to link it"
      end

      reachable
    end

    # Refused, not saved as a connection in error: #test would repair that one
    # later with no scope at all.
    def installation_repository_count(integration)
      Github::TokenService.new(integration).installation_repository_count
    rescue Github::TokenService::ConfigurationError, Github::TokenService::AuthenticationError
      raise ScopeRefused, "Could not confirm which repositories of this GitHub installation you can reach"
    end

    def refused(message)
      @company.integrations.build(
        provider: :github, connected_by: @connected_by, project: @project, status: :error,
        name: "GitHub (refused)", settings: { auth_mode: "app", error: message }
      )
    end
  end
end

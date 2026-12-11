# frozen_string_literal: true

module PersonalTools
  # Shared by the runner tools (docs/design/agent-runtimes/runner-mcp-tools.md). A tool takes
  # exactly one of `project_id` and `company_id`, and then follows the runners pages: the
  # feature gate, the policy of the page's scope, and the lookup of that scope. The tools
  # add no rule of their own; the policies, the model's validations and `Runners::Interface`
  # decide.
  module RunnerSupport
    SCOPE_NOTE = "Pass exactly one of project_id and company_id. With project_id the call reads the project's " \
                 "own runners and the company's, and writes only the project's own. With company_id it reads " \
                 "and writes the company's own runners."
    PROJECT_ID_DESCRIPTION = "Project id (from list_projects). Give this or company_id, not both."
    COMPANY_ID_DESCRIPTION = "Company id (from list_companies). Give this or project_id, not both."
    RUNNER_ID_DESCRIPTION = "Runner id (from list_runners)."
    CONFIG_NOTE = "See list_runner_types for the keys a type takes and their schema. Settings that give the agent " \
                  "access to the machine (container.allow_privileged_mounts, container.docker_socket, writable " \
                  "mounts, container.network or container.pid set to host) are set only when the user asked for " \
                  "them by name."

    # The tool's own refusal (a bad argument, a state the runner is not in): answered in-band.
    class Refusal < StandardError; end

    # Which runners a call reaches: a company's own, or a project's (and its company's).
    Scope = Struct.new(:company, :project, keyword_init: true)

    private

    # Runs the tool body and answers a refusal as the tool's error.
    def refusing
      yield
    rescue Refusal => e
      error(e.message)
    end

    # The project (`find_project!`) or the company (`resolve_company!`), which already apply the
    # token's reach, then the feature gate. Exactly one id, so a client that forgets
    # `project_id` cannot create a company runner by accident.
    def runner_scope!
      project_id = params[:project_id].presence
      company_id = params[:company_id].presence
      raise Refusal, "Give exactly one of project_id and company_id" if project_id.nil? == company_id.nil?

      scope = if project_id
                project = find_project!(project_id)
                Scope.new(company: project.company, project: project)
      else
                Scope.new(company: resolve_company!(company_id), project: nil)
      end
      require_runners!(scope.company)
      scope
    end

    def require_runners!(company)
      return if Feature.enabled?(:external_runners, company: company)

      raise Refusal, "External runners are not enabled for this company"
    end

    def authorize_runner!(scope, query)
      if scope.project
        authorize!(:runners, query, policy: Web::Company::Projects::RunnersPolicy, project: scope.project)
      else
        authorize!(:runners, query, policy: Web::Company::RunnersPolicy, company: scope.company)
      end
    end

    def allowed?(scope, query)
      authorize_runner!(scope, query)
      true
    rescue Base::UnauthorizedError
      false
    end

    # What the call reads: the page's lists. A project sees its own and the company's.
    def readable_runners(scope)
      scope.project ? Runner.visible_for_project(scope.project) : scope.company.runners.not_deleted.company_level
    end

    # What the call writes: the page's own runners. A company runner is not found from a project.
    def writable_runners(scope)
      scope.project ? scope.project.runners.not_deleted : scope.company.runners.not_deleted.company_level
    end

    def find_runner!(scope, write:, id: params[:runner_id])
      runner = (write ? writable_runners(scope) : readable_runners(scope)).find_by(id: id)
      return runner if runner

      hint = scope.project && write ? "; a company runner is managed with company_id" : ""
      raise Base::NotFoundError, "Runner #{id} not found in this #{scope.project ? 'project' : 'company'}#{hint}"
    end

    # Reads: gate, `show?`-level policy, then the runner among the readable ones.
    def find_readable_runner!(scope, query = :show?)
      authorize_runner!(scope, query)
      find_runner!(scope, write: false)
    end

    # Writes: policy, then the runner among the writable ones.
    def find_writable_runner!(scope, query)
      authorize_runner!(scope, query)
      find_runner!(scope, write: true)
    end

    def serialize_runner(runner, scope:)
      {
        id: runner.id, name: runner.name,
        scope: runner.project_id ? "project" : "company", project_id: runner.project_id,
        runner_type: runner.runner_type.to_s, status: runner.status.to_s, status_reason: runner.status_reason,
        reuse_policy: runner.reuse_policy.to_s, max_concurrency: runner.max_concurrency,
        max_environments: runner.max_environments, capabilities: runner.capabilities,
        config: runner.config.to_h, integration: serialize_integration(runner.integration),
        machines: Runners::Interface.machine_counts(runner), last_seen_at: runner.last_seen_at,
        disabled_at: runner.disabled_at, revoked_at: runner.revoked_at,
        created_by_name: runner.created_by&.name, created_at: runner.created_at, updated_at: runner.updated_at,
        can_manage: can_manage?(runner, scope)
      }
    end

    # Nothing secret: the integration's credentials are never read here.
    def serialize_integration(integration)
      return nil unless integration

      { id: integration.id, name: integration.name, provider: integration.provider.to_s,
        status: integration.status.to_s, host: integration.coder? ? integration.coder_host : nil,
        company_wide: integration.project_id.nil? }
    end

    # As the page: the policy's `update?`, and for a project call only its own runners.
    def can_manage?(runner, scope)
      @can_manage ||= {}
      @can_manage[scope.project&.id] = allowed?(scope, :update?) unless @can_manage.key?(scope.project&.id)
      @can_manage[scope.project&.id] && (scope.project.nil? || runner.project_id == scope.project.id)
    end

    def runner_page_url(runner, scope)
      routes = Rails.application.routes.url_helpers
      options = { company_slug: scope.company.slug, host: Settings.domain, protocol: Settings.protocol }
      if runner.project_id
        routes.company_project_runner_url(runner.project_id, runner, **options)
      else
        routes.company_settings_runner_url(runner, **options)
      end
    end

    # The sentence of the pages' alert for a state the runner is not in.
    def state_refusal(runner, done)
      "A #{runner.status} runner cannot be #{done}"
    end
  end
end

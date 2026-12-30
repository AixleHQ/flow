# frozen_string_literal: true

module PersonalTools
  # Base for personal-MCP tool handlers: session-less, authenticated as a
  # User via their personal token. Every data access MUST go through the same
  # Pundit policies the UI uses — the token grants exactly the user's own
  # access level, nothing more. Declare tools with the same `tool do` DSL as
  # InternalTools, plus `audience :user`.
  class Base
    extend Tools::DefinitionDSL
    include Tools::TaskLookup

    class UnauthorizedError < StandardError; end
    class NotFoundError < StandardError; end

    BOARD_PARAM = "Board key (e.g. DEV), from list_boards. Leave out to work on the whole project."
    REQUIRED_BOARD_PARAM = "Board key (e.g. DEV), from list_boards. Needed only when the project has more " \
                           "than one board."

    attr_reader :params, :user, :pinned_project, :session

    # `pinned_project:` confines the handler to one project — how the Aixle
    # Builder session serves these tools. Every project lookup below then
    # answers for that project only, so an id naming any other project reads
    # as not found, including a second project param like `target_project_id`.
    # `session:` is the Aixle Builder session serving the call, if any — so a
    # version written by the builder agent names the session, not just the user.
    # `credential:` is what the personal-MCP request authenticated with
    # (Tools::PersonalMCP::Credential); it decides the companies the call reaches.
    def initialize(params:, user:, pinned_project: nil, session: nil, credential: nil)
      @params = params.with_indifferent_access
      @user = user
      @pinned_project = pinned_project
      @session = session
      @credential = credential
    end

    def execute
      raise NotImplementedError, "#{self.class}#execute must be implemented"
    end

    private

    def version_actor
      Versions::Actor.mcp(user, session: session)
    end

    # Optional on every write tool: the version the caller read. A newer one
    # means someone else saved in between, and the call is refused instead of
    # overwriting their change.
    def base_version
      params[:base_version].presence&.to_i
    end

    # Policy gate, UI-equivalent: same policy classes and context objects the
    # controllers use. Raises UnauthorizedError (mapped to an in-band tool
    # error by the MCP handler) when the policy denies.
    # `project:` derives the company from the project (ProjectContext); pass
    # `company:` for the rare company-scoped tool that has no project. Never
    # a "current company" — see #membership_company_ids.
    def authorize!(record, query, policy:, project: nil, company: nil)
      ctx = project ? ProjectContext.new(user, {}, project: project) : BaseContext.new(user, {}, company: company)
      raise UnauthorizedError, "Not allowed to #{query.to_s.delete_suffix('?')} this resource" \
        unless policy.new(ctx, record).public_send(query)

      record
    end

    # A personal-MCP call carries no web session, so there is no
    # `session[:current_company_id]` to lean on: the company is always derived
    # from the target resource, across every company the user actively belongs
    # to whose sign-in policy the token's proofs satisfy. The Aixle Builder
    # (pinned project) runs inside a session the web gate already admitted.
    # An empty list yields `where(company_id: [])` — i.e. nothing.
    def membership_company_ids
      @membership_company_ids ||=
        if pinned_project
          user.company_memberships.active.where(company_id: pinned_project.company_id).pluck(:company_id)
        else
          credential.company_ids.presence || refuse_token_reaching_no_company!
        end
    end

    # Without this, a token whose proofs no company accepts answers every list
    # with an empty result and no error, which reads as an account with nothing in it.
    def refuse_token_reaching_no_company!
      return [] unless user.company_memberships.active.exists?

      raise UnauthorizedError,
            "This MCP #{credential.noun} was issued without a sign-in method any of your companies accepts — " \
            "sign in to Aixle, then #{credential.reissue_hint}"
    end

    # The single company to act in when a tool has no project to derive one
    # from. Unambiguous only with exactly one active membership; otherwise the
    # caller must name it explicitly.
    def resolve_company!(id = params[:company_id])
      memberships = user.company_memberships.active.where(company_id: membership_company_ids)
      membership = id.present? ? memberships.find_by(company_id: id) : sole_membership!(memberships)
      unless membership
        refuse_unproven_company!(id)
        raise NotFoundError, "You are not an active member of company #{id}"
      end

      membership.company
    end

    # Projects the user can actually reach, in ANY of their companies, filtered
    # by the same accessibility rule the UI uses.
    def find_project!(id = params[:project_id])
      id = pinned_project.id if pinned_project && id.blank?
      scope = Project.where(company_id: membership_company_ids)
      scope = scope.where(id: pinned_project.id) if pinned_project
      project = scope.find_by(id: id)
      unless project&.accessible_by?(user)
        refuse_unproven_company!(Project.for_user(user).where(id: id).pick(:company_id)) unless project
        raise NotFoundError, "Project #{id} not found"
      end

      project
    end

    def refuse_unproven_company!(company_id)
      return if pinned_project || company_id.blank?
      return unless user.company_memberships.active.exists?(company_id: company_id)

      raise UnauthorizedError,
            "Company #{company_id} requires a sign-in method this MCP #{credential.noun} was not issued with — " \
            "sign in to that company, then #{credential.reissue_hint}"
    end

    def credential
      @credential ||= Tools::PersonalMCP::Credential.token(user)
    end

    def readable_sessions
      TerminalSession.readable_by(user).where(
        "terminal_sessions.company_id IN (:ids) OR " \
        "(terminal_sessions.company_id IS NULL AND terminal_sessions.project_id IN (SELECT id FROM projects WHERE company_id IN (:ids)))",
        ids: membership_company_ids.presence || [ nil ]
      )
    end

    # Same reachability as the UI's Project.for_user, narrowed to the companies this
    # MCP token was issued for (for_user alone spans every membership). One query:
    # accessible_by? per row re-reads the membership and the collaborator row for every project.
    def accessible_projects
      scope = Project.for_user(user).where(company_id: membership_company_ids)
      scope = scope.where(id: pinned_project.id) if pinned_project
      scope
    end

    # A session the user may open: reachable (their own, or in a project they
    # can reach) AND shared by its owner for this phase of its life
    # (TerminalSession#visible_to?). Not-found rather than not-allowed, the same
    # rule Api::V1::TerminalSessionsController applies. list_sessions does name a
    # private session of a reachable project, as the Sessions & Runs list does.
    def find_session!(id = params[:session_id])
      scope = readable_sessions
      scope = scope.where(project_id: pinned_project.id) if pinned_project
      session = scope.find_by(id: id)
      raise NotFoundError, "Session #{id} not found" unless session&.visible_to?(user)

      session
    end

    # The acting user's OWN membership in the session's company — not
    # SessionCompany.membership_for, which answers for the session's owner. Used
    # to keep read-only members out of write paths.
    def session_membership(session)
      company_id = SessionCompany.company_id_for(session)
      return nil if company_id.blank?

      user.company_memberships.active.find_by(company_id: company_id)
    end

    # A run of THIS project that this user may steer. Two separate refusals:
    # a run of another project does not exist as far as the caller is concerned,
    # and a run they can see but not steer is a denial with a reason — the same
    # rule the run screen applies (WorkflowRun#controllable_by?).
    def find_step_run!(run, id = params[:step_run_id])
      run.step_runs.find_by(id: id) || raise(NotFoundError, "Step run #{id} not found in run #{run.id}")
    end

    def find_controllable_run!(project, id = params[:run_id])
      run = WorkflowRun.where(project: project).find_by(id: id)
      raise NotFoundError, "Run #{id} not found in this project" unless run
      unless run.controllable_by?(user)
        raise UnauthorizedError,
          "Run #{run.id} was started by #{run.user&.name.presence || 'someone else'} — only they or a company admin can control it"
      end

      run
    end

    # A workflow scoped to the project — never a global Workflow.find, so a
    # user can't reach another project's workflow by id.
    def find_workflow!(project, id = params[:workflow_id])
      workflow = Workflow.editable_for_project(project).find_by(id: id)
      raise NotFoundError, "Workflow #{id} not found in this project" unless workflow

      workflow
    end

    # A draft carries the live workflow's name, so a run of it says so itself.
    def draft_fields(run)
      { draft_test: run.workflow&.draft? || false, draft_of_workflow_id: run.workflow&.draft_of_id }
    end

    def task_fields(run)
      { task_number: run.board_task&.number, task_title: run.board_task&.title }
    end

    def board_resolver(project)
      Boards::Resolver.new(project, tool: self.class.default_tool_name, caller_id: user.id)
    end

    # A project starts without a board. The board tools say how to make one
    # rather than answer with an empty list the caller cannot act on.
    def require_a_board!(project)
      raise Boards::NoBoard if project.boards.none?
    end

    def refuse_board_call!(error, project)
      Boards::Telemetry.refused(error, project: project, tool: self.class.default_tool_name, caller_id: user.id)
      raise error
    end

    def find_step!(workflow, id = params[:step_id])
      step = workflow.steps.not_deleted.find_by(id: id)
      raise NotFoundError, "Step #{id} not found in this workflow" unless step

      step
    end

    def find_sub_step!(step, id = params[:sub_step_id])
      sub_step = step.sub_steps.active.find_by(id: id)
      raise NotFoundError, "Sub-step #{id} not found in this step" unless sub_step

      sub_step
    end

    # Ambiguity is an error, never a silent pick: a multi-company user writing
    # into the wrong company is not recoverable from the agent's side.
    def sole_membership!(memberships)
      loaded = memberships.to_a
      return loaded.first if loaded.one?

      raise NotFoundError, "You belong to no company" if loaded.empty?

      raise NotFoundError,
            "You belong to #{loaded.size} companies — pass company_id (see list_companies)"
    end

    def success(payload)
      text = payload.is_a?(String) ? payload : JSON.pretty_generate(payload.as_json)
      { exit_code: 0, stdout: text, stderr: "" }
    end

    def error(text)
      { exit_code: 1, stdout: "", stderr: text.to_s }
    end
  end
end

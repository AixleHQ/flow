# frozen_string_literal: true

module Api
  module V1
    class TerminalSessionsController < ApplicationController
      skip_before_action :authenticate_user!, only: []

      CHAT_INPUT_STATUSES = { invalid: :unprocessable_content, busy: :conflict, idle: :conflict, closed: :conflict,
                              unsupported: :unprocessable_content, failed: :bad_gateway }.freeze

      rescue_from TerminalSession::InvalidStateError, with: :render_invalid_state
      rescue_from Oauth::PreflightError, CloudAuth::PreflightError, with: :render_reauth_required
      rescue_from SessionService::UnsafeMcpUrlError, AgentCredential::PreflightError, SessionAdmissionService::Stopped,
                  with: :render_launch_refusal

      def show
        session = find_session(params[:id])
        render json: TerminalSessionResource.new(session, params: { viewer: current_user }).to_h
      end

      def create
        # Project.for_user, not every project of a member company: launching a
        # session is opening the project, and the project page itself is gated on
        # owner/collaborator/company-admin access.
        project = session_params[:project_id] ? Project.for_user(current_user).find(session_params[:project_id]) : nil

        if !TerminalSession.auth_setup_type?(session_params[:session_type]) && viewer_for?(project)
          return render_json_error(:forbidden, "not_authorized", "Viewers cannot launch sessions")
        end

        agent = session_params[:configured_agent_id] ? find_accessible_agent(session_params[:configured_agent_id], project) : nil

        session = SessionService.create_and_start(
          user: current_user,
          project: project,
          # Project-less auth_setup sessions authenticate a credential, which is
          # billed to a company — so name it explicitly rather than let anything
          # downstream guess.
          company: project ? nil : auth_setup_company,
          session_type: session_params[:session_type],
          agent_type: session_params[:agent_type],
          configured_agent: agent,
          params: session_params.except(:project_id, :session_type, :agent_type, :configured_agent_id, :page_ids, :edit_page_ids)
                                .merge(page_inputs: requested_page_inputs)
        )

        # `create_and_start` returns the unsaved record when validation rejects it —
        # e.g. an attached config item that belongs to another project. Serializing an
        # unpersisted session raises on its Global ID, so the client would get a 500
        # where it should get the errors it can act on.
        unless session.persisted?
          # A runner of another project or company: refused as forbidden (DESIGN.md §12.4 step 13).
          if session.errors.of_kind?(:base, :not_available)
            message = session.errors.full_messages.to_sentence
            return render_json_error(:forbidden, "runner_not_available", message)
          end

          return render_record_errors(session)
        end

        render json: TerminalSessionResource.new(session, params: { viewer: current_user }).to_h, status: :created
      end

      def destroy
        session = find_session(params[:id])
        unless session.deletable?
          render_json_error(:bad_request, "session_not_deletable", "Cannot delete active session")
          return
        end
        # A row whose reservation is still held refuses to be destroyed; saying
        # "ok" to that would report a deletion that did not happen.
        unless session.destroy
          message = session.errors.full_messages.to_sentence
          render_json_error(:conflict, "session_held", message)
          return
        end
        head :ok
      end

      # @summary Finish an active terminal session: one's own, or a step of a run one may control
      def finish
        session = find_steerable_session { |found| found.step_run&.workflow_run&.controllable_by?(current_user) }
        Sessions::Lifecycle.finish(session)
        render json: TerminalSessionResource.new(session, params: { viewer: current_user }).to_h
      end

      # @summary Suspend an interactive session, keeping its files and conversation for its owner to Restore
      def suspend
        session = find_steerable_session { |found| Sessions::Suspension.allowed?(found, current_user) }
        Sessions::Lifecycle.suspend(session, by: current_user)
        render json: TerminalSessionResource.new(session.reload, params: { viewer: current_user }).to_h
      end

      # @summary Start a session that continues a suspended one
      def restore
        session = current_user.terminal_sessions.find(params[:id])
        restored = SessionService.restore(session: session, user: current_user)
        return render_record_errors(restored) unless restored.persisted?

        render json: TerminalSessionResource.new(restored, params: { viewer: current_user }).to_h, status: :created
      end

      # @summary Throw away an authentication session so a fresh one can start
      def reset
        session = current_user.terminal_sessions.auth_sessions.find(params[:id])
        Sessions::Lifecycle.reset_auth(session)
        render json: TerminalSessionResource.new(session.reload, params: { viewer: current_user }).to_h
      end

      # Cap the bytes served (and buffered) per replay request. The raw PTY stream
      # can be large (TUI redraw spam); serve only the tail so neither the server
      # nor the browser buffers an unbounded blob.
      MAX_LOG_BYTES = 2 * 1024 * 1024

      # @summary Stream a finished session's captured terminal log (raw ANSI bytes)
      def terminal_log
        session = find_readable_session(params[:id])
        unless session.concluded? || session.suspended? || session.restored?
          return render_json_error(:not_found, "not_found", "The terminal log is kept once the session ends")
        end

        log = session.session_logs.find_by(name: "terminal_output.log")
        return render_json_error(:not_found, "not_found", "This session has no terminal log") unless log&.file

        response.set_header("X-Log-Truncated", "true") if log.file_size.to_i > MAX_LOG_BYTES
        # Masked again on the way out: a log stored before the masking learned to see
        # through the TUI's colour codes and line wraps still holds what it missed.
        content = Sessions::SecretRedactor.for_session(session).terminal(read_log_tail(log))
        send_data content, type: "text/plain; charset=utf-8", disposition: "inline"
      end

      def chat
        session = find_readable_session(params[:id])
        result = Sessions::Chat::Reader.new(session, cursor: params[:cursor]).call
        return head :not_found if result.status == :unsupported

        render json: result.to_h
      end

      # @summary Send a message to the agent of one's own live session, as typed at its prompt
      def chat_message
        render_chat_input(Sessions::ChatInput.new(find_session(params[:id])).say(params[:text]))
      end

      # @summary Interrupt the agent's turn in one's own live session
      def chat_stop
        render_chat_input(Sessions::ChatInput.new(find_session(params[:id])).stop)
      end

      private

      def render_chat_input(result)
        return head :no_content if result.ok?

        render_json_error(CHAT_INPUT_STATUSES.fetch(result.status), "chat_#{result.status}", result.error)
      end

      # Session-start preflight (§4.6): block launch with a "Connect …" CTA rather
      # than starting a session doomed to fail during provisioning. Both errors carry
      # the same entry shape, so the client renders one list.
      def render_reauth_required(error)
        render_json_error(:unprocessable_content, "reauth_required", error.message,
                          details: { connections: error.connections })
      end

      # UnsafeMcpUrlError (F34): a selected MCP server's URL failed the launch-time safety re-check.
      # Stopped: the session cannot proceed at all — a suspended company, a run
      # already cancelled. The message is the whole answer.
      def render_launch_refusal(error)
        code = case error
        when SessionService::UnsafeMcpUrlError then "unsafe_mcp_url"
        when AgentCredential::PreflightError then "agent_credential_unavailable"
        else "session_stopped"
        end
        render_json_error(:unprocessable_content, code, error.message)
      end

      def render_invalid_state(error)
        render_json_error(:bad_request, "invalid_state", error.message)
      end

      # Which company an auth_setup session authenticates a credential for.
      #
      # An explicit company_id wins (validated against the user's ACTIVE memberships,
      # so it can never name a company they left). Otherwise it is the company the
      # request is already acting for — the one the profile page that opened this
      # session is showing. Falling back to "only if they belong to exactly one"
      # left every multi-company user with a company-less session, and the credential
      # such a session writes cannot be saved at all.
      def auth_setup_company
        if params[:company_id].present?
          wanted = params[:company_id].to_i
          # Membership checked on the already-loaded list, but the company is loaded
          # directly: dereferencing :company off that list is what Bullet's "USE eager
          # loading" gate rejects, and eager-loading it on every request trips the
          # opposite gate. Same tension as AuthConcern#current_company.
          return nil unless current_user.active_memberships.any? { |m| m.company_id == wanted }

          # ::Company — inside Api::V1 the bare constant resolves to the controller
          # namespace module, not the model.
          return ::Company.find_by(id: wanted)
        end

        current_company
      end

      def auth_policy_company
        if params[:id].present?
          column = params[:id].to_s.match?(/\A\d+\z/) ? :id : :route_token
          terminal_session = TerminalSession.readable_by(current_user).find_by(column => params[:id])
          return SessionCompany.company_for(terminal_session) || current_company
        end

        project_id = params.dig(:terminal_session, :project_id)
        project = Project.for_user(current_user).find_by(id: project_id) if project_id.present?
        project ? project.company : (auth_setup_company || current_company)
      end

      # Read at most the last MAX_LOG_BYTES of the attachment. Seek to the tail on
      # the underlying IO so large files are not fully loaded; fall back to a
      # read-then-slice if the storage IO is not seekable.
      def read_log_tail(log)
        size = log.file_size.to_i
        log.file.open do |io|
          io.seek(size - MAX_LOG_BYTES) if size > MAX_LOG_BYTES
          io.read
        end
      rescue StandardError
        content = log.file.read.to_s
        content.bytesize > MAX_LOG_BYTES ? content.byteslice(-MAX_LOG_BYTES, MAX_LOG_BYTES) : content
      end

      def session_params
        params.require(:terminal_session).permit(
          :project_id, :session_type, :agent_type, :configured_agent_id, :mode,
          :initial_prompt, :requested_model, :reasoning_effort, :runner_id, :interface,
          tool_ids: [], skill_ids: [], mcp_server_ids: [],
          input_asset_ids: [], repository_ids: [], config_item_ids: [], integration_ids: [], tracker_ids: [],
          page_ids: [], edit_page_ids: [],
          session_config: [ :bmad_enabled, { bmad_modules: [] } ],
          mcp_tool_limits: {}
        )
      end

      # Edit wins where a page is picked for both (docs/design/interactive-pages.md §6.5).
      def requested_page_inputs
        inputs = Array(session_params[:page_ids]).to_h { |id| [ id.to_i.to_s, "read" ] }
        Array(session_params[:edit_page_ids]).each { |id| inputs[id.to_i.to_s] = "edit" }
        inputs
      end

      def find_session(id)
        if id.to_s.match?(/^\d+$/)
          current_user.terminal_sessions.find(id)
        else
          current_user.terminal_sessions.find_by!(route_token: id)
        end
      end

      # One's own session, or one in a project the caller can open that the block lets them
      # steer. 404 for any other, like every action on someone else's session.
      def find_steerable_session
        own = current_user.terminal_sessions.find_by(id: params[:id])
        return own if own

        session = TerminalSession.readable_by(current_user).find(params[:id])
        raise ActiveRecord::RecordNotFound unless yield(session)

        session
      end

      # Read-only lookup for the log replay: the user's own sessions PLUS
      # sessions in projects they can reach, the latter only while the owner
      # shares them (TerminalSession#visible_to?). Everything else here stays
      # owner-scoped through #find_session — replaying someone's log is a share
      # the owner opted into; finishing or deleting their session is not.
      # 404 rather than 403: a session the owner keeps private should not be
      # distinguishable from one that does not exist.
      def find_readable_session(id)
        scope = TerminalSession.readable_by(current_user)
        session = if id.to_s.match?(/^\d+$/)
          scope.find(id)
        else
          scope.find_by!(route_token: id)
        end

        raise ActiveRecord::RecordNotFound unless session.visible_to?(current_user)

        session
      end

      # Agents are project-scoped, so a project-less session has none to pick.
      def find_accessible_agent(id, project)
        (project ? Agent.visible_for_project(project) : Agent.none).find(id)
      end

      # Viewer check against the company the session is billed to: the project's,
      # or for a project-less session the one #auth_setup_company names.
      def viewer_for?(project)
        company_id = project ? project.company_id : auth_setup_company&.id
        membership = company_id && current_user.active_memberships.find { |m| m.company_id == company_id }
        membership.nil? || membership.viewer?
      end
    end
  end
end

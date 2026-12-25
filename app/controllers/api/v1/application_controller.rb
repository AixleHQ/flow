# frozen_string_literal: true

module Api
  module V1
    class ApplicationController < ::ApplicationController
      wrap_parameters false
      include Pundit::Authorization
      include AuthorizationConcern
      include PaginationConcern
      include JsonErrorRendering
      include ProviderCallBudget

      # Cookie-authenticated, so CSRF-protected like the web tree: SameSite=Lax
      # leaves same-site origins (sibling subdomains, anything served under the
      # app's host) able to post a form here. apiFetch sends X-CSRF-Token on
      # every call. Machine endpoints opt out in Api::V1::Internal.
      protect_from_forgery with: :exception
      before_action :authenticate_user!
      before_action :refuse_company_out_of_reach
      # The web tree's company sign-in gate, answered for the company this
      # request acts in rather than the one the browser happens to be on.
      before_action :enforce_company_auth_policy
      # Authorize-by-default: every action in the api/v1 tree is Pundit-checked.
      before_action :dynamic_authorize!
      # Defense-in-depth verb backstop: a read-only client may only issue safe requests.
      before_action :deny_read_only_mutation!

      # Tripwire (test/dev only): fail loudly if an action never called `authorize`.
      # Kept off in production so a coverage gap can't turn into a 500 — the
      # NotDefinedError rescue below already makes prod fail closed (403).
      if Rails.env.test? || Rails.env.development?
        after_action :verify_authorized
      end

      rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized
      # Fail closed: a controller shipped without a policy denies (403) instead of 500.
      rescue_from Pundit::NotDefinedError, with: :user_not_authorized
      rescue_from ActiveRecord::RecordNotFound, with: :record_not_found
      # A failed validation is the client's problem, not a server fault: without this, every
      # `save!`/`create!` in the tree answers 500 with no hint of which field was rejected.
      rescue_from ActiveRecord::RecordInvalid, with: :record_invalid
      rescue_from ActionController::InvalidAuthenticityToken, with: :invalid_authenticity_token
      rescue_from ActionController::ParameterMissing, with: :parameter_missing
      rescue_from Versions::StaleVersion, with: :stale_version
      rescue_from Versions::InUse, with: :entity_in_use
      rescue_from Boards::Error, with: :board_refused

      private

      def policy_context
        BaseContext.new(current_user, params)
      end

      # Defense-in-depth verb backstop, mirroring the policies' read_only?
      # classification and failing CLOSED:
      # - a resolvable company context (project's company / explicit company):
      #   deny unless the user has a non-viewer ACTIVE membership THERE;
      # - no company context: deny users with zero active memberships and pure
      #   viewers. Super admins (no memberships by design) are exempt.
      def deny_read_only_mutation!
        return if request.get? || request.head?
        return unless current_user
        return if current_user.super_admin?

        user_not_authorized if read_only_request?
      end

      def read_only_request?
        if (company = backstop_company)
          membership = current_user.company_memberships.usable.find_by(company_id: company.id)
          membership.nil? || membership.viewer?
        else
          current_user.active_memberships.none? || current_user.active_memberships.all?(&:viewer?)
        end
      end

      def refuse_company_out_of_reach
        record_not_found if company_in_path_out_of_reach?
      end

      def backstop_company
        ctx = policy_context
        ctx.respond_to?(:company) ? ctx.company : nil
      end

      def enforce_company_auth_policy
        return unless current_user
        return if current_user.super_admin?

        company = auth_policy_company
        return if company_auth_policy_satisfied?(company)

        step_up_url = step_up_path(company_id: company.id)
        render_json_error(:forbidden, "step_up_required", "Sign in the way this company requires to continue",
                          details: { stepUpUrl: step_up_url })
      end

      def auth_policy_company
        backstop_company || current_company
      end

      def authenticate_user!
        render_json_error(:unauthorized, "unauthenticated", "Sign in to continue") unless signed_in?
      end

      def user_not_authorized
        render_json_error(:forbidden, "not_authorized", "Not authorized")
      end

      def stale_version(error)
        render_json_error(:conflict, "stale_version", error.message,
                          details: { currentVersionNumber: error.current_number })
      end

      def entity_in_use(error)
        render_json_error(:unprocessable_content, "entity_in_use", error.message,
                          details: { usages: error.usages })
      end

      def board_refused(error)
        status = error.is_a?(Boards::BoardConflict) ? :conflict : :unprocessable_content
        render_json_error(status, error.code, error.message)
      end

      def record_not_found
        render_json_error(:not_found, "not_found", "Record not found")
      end

      def invalid_authenticity_token
        render_json_error(:unprocessable_content, "invalid_csrf_token", "Invalid or missing CSRF token")
      end

      def parameter_missing(error)
        render_json_error(:bad_request, "missing_parameter", error.message)
      end

      def record_invalid(exception)
        record = exception.record
        return render_record_errors(record) if record&.errors&.any?

        render_json_error(:unprocessable_content, "validation_failed", exception.message, details: { fields: {} })
      end
    end
  end
end

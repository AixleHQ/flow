# frozen_string_literal: true

# The API Aixle's own apps call: Aixle Work, the terminal CLI, later the mobile
# app (docs/design/client-api.md). Every request carries the access token of an
# OAuth grant with the `cli` scope, which only those apps can get
# (MCPAuth::FirstPartyClients); a browser cookie is never read, so there is no
# CSRF to guard against.
#
# A grant reaches the companies whose sign-in policy the consenting browser
# session satisfied (Tools::PersonalMCP::Credential), exactly as the web checks
# a company's policy on each of its pages. Everything here stays inside that.
module Api
  module Client
    class ApplicationController < ActionController::API
      class BadRequest < StandardError
        attr_reader :code

        def initialize(code, message)
          @code = code
          super(message)
        end
      end

      before_action :authenticate_client!
      before_action :refuse_grant_reaching_no_company

      rescue_from ActiveRecord::RecordNotFound, with: :not_found
      rescue_from BadRequest do |error|
        render_error(:bad_request, error.code, error.message)
      end

      private

      attr_reader :current_grant

      def current_user = current_grant.user

      def authenticate_client!
        grant = MCPAuthToken.authenticate(bearer_token)
        if grant.nil?
          response.set_header("WWW-Authenticate", 'Bearer realm="Aixle", error="invalid_token"')
          return render_error(:unauthorized, "invalid_token",
                              "Sign in again: the access token is missing, expired or revoked")
        end
        unless grant.cli?
          response.set_header("WWW-Authenticate",
                              "Bearer realm=\"Aixle\", error=\"insufficient_scope\", scope=\"#{MCPAuth::Endpoints::CLI_SCOPE}\"")
          return render_error(:forbidden, "insufficient_scope", "This sign-in was not made by an Aixle app")
        end

        grant.note_use!
        @current_grant = grant
      end

      def bearer_token
        header = request.headers["Authorization"].to_s
        header.delete_prefix("Bearer ") if header.start_with?("Bearer ")
      end

      # The companies this grant reaches: memberships whose sign-in policy the
      # grant's proofs satisfy, read on every request.
      def reach_company_ids
        @reach_company_ids ||= Tools::PersonalMCP::Credential.grant(current_grant).company_ids
      end

      # An account in no company has nothing to show and gets empty lists; one
      # whose grant reaches none of its companies is told so, and which ones,
      # rather than shown nothing.
      def refuse_grant_reaching_no_company
        return if reach_company_ids.any?

        left_out = unreachable_companies
        return if left_out.empty?

        render json: { error: "no_company_reach",
                       message: "This sign-in reaches none of your companies: sign the app in again, and sign in " \
                                "to Aixle the way they require when it asks",
                       unreachable: left_out }, status: :forbidden
      end

      def unreachable_companies
        Company.where(id: current_user.company_memberships.active.select(:company_id))
               .where.not(id: reach_company_ids).order(:name)
               .map { |company| { id: company.id, slug: company.slug, name: company.name, reason: "sign_in_method" } }
      end

      def absolute_url(path) = path && "#{Settings.protocol}://#{Settings.domain}#{path}"

      def not_found = render_error(:not_found, "not_found", "Not found")

      def render_error(status, code, message)
        render json: { error: code, message: message }, status: status
      end
    end
  end
end

# frozen_string_literal: true

module Web
  module Company
    class MembersPolicy < ApplicationPolicy
      def index?
        true
      end

      # Inviting, changing and removing the client's people is the client's own
      # admins' job; an agency's rows are kept by the agency (Agencies::AccessSync).
      # Owners are the owners' own: an admin who could demote or remove one could
      # take the company's billing and its way in for themselves.
      def create?
        client_admin? && (owner? || !granting_owner?)
      end

      def resend?
        client_admin? && same_company? && !target_membership.delegated? && owner_untouched?
      end

      def update?
        client_admin? && same_company? && !target_membership.delegated? && not_changing_own_role? && owner_untouched?
      end

      def destroy?
        client_admin? && same_company? && !target_membership.delegated? && not_self? && owner_untouched?
      end

      private

      # Deliberately raising (`find_by!`, not `find_by`): a foreign admin passes
      # admin?, so `&&` does not short-circuit and this scoped lookup misses
      # this company's member, raising RecordNotFound — which
      # show_exceptions=:rescuable turns into a 404. Non-admins never reach here
      # because `admin? &&` short-circuits first, so they get a plain policy
      # denial (302 + alert). That split is the response contract pinned by
      # AuthorizationMatrix#assert_company_admin_only.
      def target_membership
        @target_membership ||= context.company.company_memberships.find_by!(user_id: context.params[:id])
      end

      def same_company?
        target_membership.present?
      end

      def not_self?
        context.params[:id].to_s != current_user.id.to_s
      end

      def owner_untouched?
        owner? || (!target_membership.owner? && !granting_owner?)
      end

      def granting_owner?
        requested = context.params[:user]
        requested.respond_to?(:key?) && requested[:role].to_s == "owner"
      end

      def not_changing_own_role?
        return true unless context.params[:user]&.key?(:role)

        not_self?
      end
    end
  end
end

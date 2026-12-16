# frozen_string_literal: true

module Admin
  class UsersController < Admin::ApplicationController
    def authorized_action?(resource, action)
      return false if action.to_sym == :destroy && resource.is_a?(User) && resource.deleted?

      super
    end

    # Operators are added, changed and removed from the console only
    # (docs/operations/operator-accounts.md): an operator who could edit another
    # one here could reset their password and codes and take the account over.
    def scoped_resource
      super.non_operators
    end

    def resource_params
      params_hash = super
      if params_hash[:password].blank? && params_hash[:password_confirmation].blank?
        params_hash.delete(:password)
        params_hash.delete(:password_confirmation)
      end
      params_hash
    end

    # Soft delete instead of a hard destroy: board activities (and other
    # historical records) referencing this user must be preserved, and a real
    # DELETE would violate the FK on board_activities.actor_id.
    # A company's only owner or only admin is refused, as permanent delete does.
    def destroy
      user = requested_resource
      refusal = soft_delete_unless_last_administrator(user)
      return redirect_to(admin_user_path(user), alert: refusal) if refusal

      redirect_to(
        after_resource_destroyed_path(user),
        notice: "User was successfully deleted."
      )
    end

    # Irreversible hard delete, distinct from the soft-delete #destroy above.
    # The admin must type the exact email to confirm, and the view adds a
    # data-turbo-confirm prompt.
    def permanent_destroy
      user = requested_resource

      if params[:confirm_email].to_s.strip.casecmp?(user.email)
        Users::PermanentDeletionService.call(user: user, actor: true_user)
        redirect_to admin_users_path, notice: "User was permanently deleted."
      else
        redirect_to admin_user_path(user),
                    alert: "Confirmation email did not match. User was not deleted."
      end
    rescue Users::PermanentDeletionService::Error => e
      redirect_to admin_user_path(user), alert: e.message
    rescue ActiveRecord::RecordNotDestroyed => e
      redirect_to admin_user_path(user), alert: "User could not be deleted: #{e.message}"
    rescue ActiveRecord::InvalidForeignKey
      redirect_to admin_user_path(user), alert: "User could not be deleted: a database constraint prevented removal. Please contact engineering."
    end

    def restore
      user = requested_resource

      unless user.deleted?
        return redirect_to admin_user_path(user), alert: "User is not deleted."
      end

      user.restore!
      redirect_to admin_user_path(user), notice: "User was restored."
    end

    # Ends every browser sign-in of the user (a lost laptop, a leaked cookie).
    def sign_out_everywhere
      user = requested_resource
      ended = UserSession.revoke_all_for!(user)
      audit!(user, "sessions_revoked", "#{true_user.email} signed #{user.email} out everywhere (#{ended} session(s))")
      redirect_to admin_user_path(user), notice: "Signed #{user.email} out of #{ended} session(s)."
    end

    def impersonate
      audit!(requested_resource, "impersonate_start", "#{true_user.email} impersonating #{requested_resource.email}")
      impersonate_user(requested_resource)
      redirect_to app_home_path
    end

    def stop_impersonate
      impersonated = acted_on(current_user)
      audit!(impersonated, "impersonate_stop", "#{true_user.email} stopped impersonating #{impersonated.email}")
      stop_impersonating_user
      redirect_to admin_users_path
    end

    private

    # Locks the user's administered companies first, in id order (the row lock
    # CompanyMembership#others_active_as? takes): two operators deleting a
    # company's two owners at once would otherwise both pass the check.
    def soft_delete_unless_last_administrator(user)
      ActiveRecord::Base.transaction do
        company_ids = user.company_memberships.active.direct.administering.select(:company_id)
        Company.lock.where(id: company_ids).order(:id).to_a

        refusal = Users::LastAdministratorGuard.refusal_for(user, verb: "delete")
        user.soft_delete! unless refusal
        refusal
      end
    end

    def audit!(auditable, action, comment)
      Audit.create!(auditable:, action:, comment:, user: true_user, audited_changes: {},
                    remote_address: request.remote_ip, request_uuid: request.uuid)
    end
  end
end

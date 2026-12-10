# frozen_string_literal: true

module Admin
  # Who owns a company, set by an operator: when the person the backfill named
  # is not the customer's, or when no owner of the company can be reached any
  # more. The membership's own rules still hold, so the last owner stays one.
  class CompanyOwnersController < Admin::ApplicationController
    before_action :set_membership

    def update
      change_role("owner", "#{@membership.user.email} is now an owner of #{@company.name}.")
    end

    def destroy
      return back(alert: "#{@membership.user.email} is not an owner of #{@company.name}.") unless @membership.owner?

      change_role("admin", "#{@membership.user.email} is now an admin of #{@company.name}, not an owner.")
    end

    private

    def set_membership
      @company = Company.find(params[:company_id])
      @membership = @company.company_memberships.direct.active.find(params[:id])
      acted_on(@membership)
    end

    def change_role(role, notice)
      return back(notice: notice) if @membership.update(role: role)

      back(alert: @membership.errors.full_messages.to_sentence)
    end

    def back(**flash)
      redirect_to new_admin_company_invitation_path(@company), status: :see_other, **flash
    end
  end
end

# frozen_string_literal: true

module Users
  # Whether removing `user` would leave one of their companies with no owner or
  # no admin. Both delete paths in /admin ask it: the soft delete
  # (Admin::UsersController#destroy) and PermanentDeletionService. It returns the
  # refusal instead of raising, so each caller keeps its own error type.
  class LastAdministratorGuard
    # => String or nil. `verb` names the action in the message ("delete").
    def self.refusal_for(user, verb:)
      user.company_memberships.active.direct.administering.includes(:company).find_each do |membership|
        company = membership.company
        if membership.owner? && !other_owner?(company, user)
          return "Cannot #{verb} #{user.email}: they are the only owner of " \
                 "\"#{company.name}\". Make another member an owner first."
        end
        next if CompanyMembership.heir_for(company, excluding_user: user)

        return "Cannot #{verb} #{user.email}: they are the only admin of " \
               "\"#{company.name}\". Appoint another admin first."
      end
      nil
    end

    def self.other_owner?(company, user)
      company.company_memberships.active.direct.owners.of_present_users.where.not(user_id: user.id).exists?
    end
    private_class_method :other_owner?
  end
end

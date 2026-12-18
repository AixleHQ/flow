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
        others = company.company_memberships.active.direct.standing_in_for(user).where.not(user_id: user.id)
        if membership.owner? && !others.owners.exists?
          return "Cannot #{verb} #{user.email}: they are the only owner of " \
                 "\"#{company.name}\". Make another member an owner first."
        end
        next if others.administering.exists?

        return "Cannot #{verb} #{user.email}: they are the only admin of " \
               "\"#{company.name}\". Appoint another admin first."
      end
      nil
    end
  end
end

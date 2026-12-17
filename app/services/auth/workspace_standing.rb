# frozen_string_literal: true

module Auth
  # Why someone who has just proved who they are has no workspace to enter, told
  # workspace by workspace. Each case asks something different of them: an
  # invitation is accepted from its email, and only a request waits on an
  # administrator.
  #
  # Only for a person who has proved their account (a password, a redirect
  # sign-in, an emailed link): it names workspaces and says whether their domain
  # is free, which nobody else may learn about an address.
  class WorkspaceStanding
    def initialize(user)
      @user = user
    end

    def to_h
      {
        email: @user.email,
        invitations: invitations,
        requests: names(requests),
        suspended: names(memberships.select(&:suspended?)),
        removed: names(memberships.select(&:revoked?)),
        pending_deletion: names(pending_deletion),
        support_email: Settings.support_email,
        domain: domain,
        can_create_workspace: can_create_workspace?
      }
    end

    private

    # A workspace that is not running admits nobody, so it is no way in.
    def memberships
      @memberships ||= @user.company_memberships.not_active.joins(:company).merge(Company.active)
                            .includes(:company).order(:id).to_a
    end

    # A member of a company marked for deletion: nobody can enter it, and the
    # person is told why rather than shown nothing.
    def pending_deletion
      @user.company_memberships.active.of_companies_pending_deletion.includes(:company).order(:id).to_a
    end

    def invitations
      memberships.select { |m| m.invited? && invitation?(m) }.map do |membership|
        {
          workspace: membership.company.branded_name,
          invited_on: membership.invited_at&.to_date&.iso8601,
          expires_on: membership.invited_at && (membership.invited_at + CompanyMembership::INVITATION_VALID_FOR).to_date.iso8601,
          expired: membership.invitation_expired?
        }
      end
    end

    # Domain auto-join writes an `invited` row with neither: that one is a
    # request for an administrator to approve, not an invitation to accept.
    def invitation?(membership)
      membership.invited_at.present? || membership.invited_by_id.present?
    end

    def requests
      memberships.select { |m| m.invited? && !invitation?(m) }
    end

    def names(list) = list.map { |membership| membership.company.branded_name }

    def domain = @user.email.to_s.split("@").last

    def can_create_workspace?
      Deployment.self_serve_signup? && WorkspaceOnboardingForm.domain_available?(@user.email)
    end
  end
end

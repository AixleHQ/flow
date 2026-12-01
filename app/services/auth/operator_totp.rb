# frozen_string_literal: true

module Auth
  # A super admin's authentication codes, the second key /admin asks for (AD-19).
  #
  # Operators do not enrol themselves: another operator sets the codes up in /admin,
  # and the first operator of an installation, who has nobody to do it for them, gets
  # them from the console (docs/operations/operator-accounts.md). The secret is live at
  # once, with no confirming code, because whoever sets it up hands it to its owner.
  module OperatorTotp
    class NotAnOperator < StandardError; end

    module_function

    # @return [String] the otpauth:// URI, which carries the secret
    def provision!(user, actor: nil, remote_address: nil, request_uuid: nil)
      raise NotAnOperator, "#{user.email} is not a super admin" unless user.super_admin?

      User.transaction do
        user.update!(totp_secret: ROTP::Base32.random, totp_confirmed_at: Time.current)
        by = actor&.email || "the console"
        Audit.create!(auditable: user, action: "totp_provisioned", user: actor, username: by,
                      comment: "#{by} set up authentication codes for #{user.email}", audited_changes: {},
                      remote_address:, request_uuid:)
      end
      user.totp_provisioning_uri(issuer: Settings.project_name)
    end

    def proved?(user_session)
      return false if user_session.nil?

      user_session.proofs.joins(:identity_provider)
                  .exists?(identity_providers: { kind: "totp", scope: "deployment" })
    end
  end
end

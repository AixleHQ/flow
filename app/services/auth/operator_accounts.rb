# frozen_string_literal: true

module Auth
  # Adds and removes operators (super admins), from the console only: /admin cannot
  # see operators, so one operator cannot make another or take another's account
  # over (docs/operations/operator-accounts.md).
  module OperatorAccounts
    Added = Data.define(:user, :password, :totp_uri)

    module_function

    # A new account, never an existing one: an operator belongs to no company and
    # cannot sign in at /login, so promoting a customer's account would lock them
    # out of their own work.
    #
    # @return [Added] the password and the otpauth:// URI, to hand to the person once
    def add!(email:, name: nil)
      password = SecureRandom.base58(24)
      user = User.transaction do
        user = User.create!(email:, name: name.presence || email.split("@").first, password:,
                            password_confirmation: password, super_admin: true, state: :active)
        audit!(user, "operator_added", "the console added #{user.email} as an operator")
        user
      end
      Added.new(user:, password:, totp_uri: OperatorTotp.provision!(user))
    end

    # The account stays, suspended, so the trail of what it did keeps its name.
    #
    # @raise [ActiveRecord::RecordNotFound] when no operator has the address
    def remove!(email:)
      user = User.operators.find_by!("lower(email) = ?", email.downcase)
      User.transaction do
        user.update!(super_admin: false)
        user.suspend! if user.may_suspend?
        audit!(user, "operator_removed", "the console removed #{user.email} as an operator")
      end
      user.revoke_live_access!
      user
    end

    def audit!(user, action, comment)
      Audit.create!(auditable: user, action:, comment:, username: "the console", audited_changes: {})
    end
    private_class_method :audit!
  end
end

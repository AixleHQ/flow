# frozen_string_literal: true

module SelfHosted
  # The first company and its admin on a fresh self-hosted install, so the first page
  # a new install shows is a sign-in rather than a console session. The compose
  # stack's `migrate` service runs it after db:prepare (deploy/compose/compose.yml).
  #
  # Does nothing once any user exists: it runs on every start, and an upgrade must not
  # mint a second admin. The company claims the admin's email domain because a company
  # must claim one; it auto-accepts nobody, so the claim lets no one in by itself.
  class Bootstrap
    Result = Data.define(:created, :email, :password)

    COMPANY_NAME = "My Company"

    def self.call(email:, password: nil) = new(email:, password:).call

    def initialize(email:, password:)
      @email = email.to_s.strip.downcase
      @password = password.presence
    end

    def call
      return Result.new(created: false, email: @email, password: nil) if User.exists?

      password = @password || SecureRandom.base58(20)
      ActiveRecord::Base.transaction do
        company = Company.create!(name: COMPANY_NAME, email_domain: @email.split("@").last,
                                  state: :active, auto_accept_users: false)
        user = User.create!(email: @email, name: @email.split("@").first, password: password,
                            password_confirmation: password, state: :active)
        CompanyMembership.create!(user: user, company: company, role: :admin, state: :active,
                                  accepted_at: Time.current)
      end
      Result.new(created: true, email: @email, password: @password ? nil : password)
    end
  end
end

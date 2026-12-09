# frozen_string_literal: true

module Agencies
  # Puts a person on an agency's staff by address and mails them the link. The
  # account is created if the address has none, as a company invitation does.
  class StaffInvitation
    Result = Struct.new(:ok, :message, :errors, keyword_init: true) do
      def ok? = ok
    end

    def self.call(...) = new(...).call

    def initialize(agency:, inviter:, email:, role: nil, client_role: nil, all_clients: false, company_ids: [])
      @agency = agency
      @inviter = inviter
      @email = email.to_s.strip.downcase
      @role = role.presence || "member"
      @client_role = client_role.presence || "employee"
      @all_clients = ActiveModel::Type::Boolean.new.cast(all_clients) || false
      @company_ids = Array(company_ids)
    end

    def call
      return failure(email: "Enter an email address") unless @email.match?(URI::MailTo::EMAIL_REGEXP)

      user = User.find_or_initialize_by(email: @email)
      user.name = @email.split("@").first if user.name.blank?
      member = @agency.agency_memberships.find_or_initialize_by(user: user)
      return failure(email: "#{@email} is already on the staff") if member.persisted? && !member.revoked?

      AgencyMembership.transaction do
        user.save!
        member.assign_attributes(role: @role, client_role: @client_role, all_clients: @all_clients, state: "invited",
                                 invited_at: Time.current, invited_by: @inviter, accepted_at: nil)
        member.save!
        member.assign_clients!(@company_ids)
      end
      AgencyMailer.staff_invitation(member).deliver_later
      Result.new(ok: true, message: "Invitation sent to #{@email}")
    rescue ActiveRecord::RecordInvalid => e
      failure(e.record.errors.to_hash(true))
    end

    private

    def failure(errors) = Result.new(ok: false, errors: errors)
  end
end

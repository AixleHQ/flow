# frozen_string_literal: true

module Agencies
  # Opening proposals and requests (docs/design/agency-partners.md §5.1, §5.2).
  module ClientRequests
    Result = Struct.new(:ok, :message, :errors, keyword_init: true) do
      def ok? = ok
    end

    REQUEST_SENT = "If that address belongs to an admin of a workspace, its admins have the request now."

    module_function

    # Nothing is created but the request: the client's admin creates the workspace
    # from the emailed link, ticking the Terms for their own company.
    def propose(agency:, by:, email:, workspace_name:)
      request = agency.client_requests.new(kind: "proposal", email: email, workspace_name: workspace_name.to_s.strip,
                                           requested_by: by)
      return failure(request.errors.to_hash(true)) unless request.valid?

      form = WorkspaceOnboardingForm.new(name: request.workspace_name, email: request.email)
      form.validate
      domain_errors = form.errors.to_hash(true).slice(:email, :email_domain)
      return failure(email: domain_errors.values.flatten.first) if domain_errors.any?

      request.save!
      AgencyMailer.proposal(request).deliver_later
      Result.new(ok: true, message: "Sent #{request.email} a link to create #{request.workspace_name}")
    end

    # The same answer whoever the address belongs to: an agency must not learn
    # from it who administers which workspace. An address that reaches no
    # workspace still leaves a request with no company, which nobody receives and
    # which expires like any other, so the console's list cannot tell either.
    def ask(agency:, by:, email:)
      address = email.to_s.strip.downcase
      return failure(email: "Enter an email address") unless address.match?(URI::MailTo::EMAIL_REGEXP)
      return Result.new(ok: true, message: REQUEST_SENT) if agency.client_requests.with_kind(:request).open.exists?(email: address)

      targets = companies(User.find_by(email: address), agency)
      agency.client_requests.create!(kind: "request", email: address, requested_by: by) if targets.empty?
      targets.each do |company|
        request = agency.client_requests.create!(kind: "request", email: address, company: company, requested_by: by)
        Notifications.publish("agency.request_received", subject: request, company: company, actor: by)
        company.company_memberships.active.direct.where(role: "admin").includes(:user).find_each do |admin|
          AgencyMailer.request_received(request, admin.user).deliver_later
        end
      end
      Result.new(ok: true, message: REQUEST_SENT)
    end

    def companies(user, agency)
      return [] if user.nil?

      Company.active.where(id: user.company_memberships.active.direct.where(role: "admin").select(:company_id))
             .where.not(id: AgencyAttachment.live.select(:company_id))
             .where.not(id: AgencyOwnWorkspace.select(:company_id))
             .where.not(id: agency.client_requests.open.where.not(company_id: nil).select(:company_id))
             .to_a
    end

    def failure(errors) = Result.new(ok: false, errors: errors)
  end
end

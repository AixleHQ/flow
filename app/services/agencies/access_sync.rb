# frozen_string_literal: true

module Agencies
  # Keeps the delegated CompanyMembership rows of one agency in step with the
  # agency's own records (docs/design/agency-partners.md §6.2): who is on its
  # staff, which clients each person was given, the role they hold there, which
  # clients are attached and whether the agency is active.
  #
  # Every check inside a workspace already asks for an active membership, so the
  # agency's access is those rows and nothing else. They are derived, never edited
  # by hand: running this again from any state converges on the same rows.
  class AccessSync
    def self.for_agency(agency) = new(agency).call
    def self.for_membership(membership) = new(membership.agency).call

    # A person whose direct membership in `company` ended may still have the
    # agency's access there.
    def self.for_user_in(company, user_id)
      Agency.where(id: AgencyMembership.active.where(user_id: user_id).select(:agency_id))
            .where(id: AgencyAttachment.live.where(company_id: company.id).select(:agency_id))
            .find_each { |agency| for_agency(agency) }
    end

    def initialize(agency)
      @agency = agency
      @added = Hash.new { |h, k| h[k] = [] }
      @removed = Hash.new { |h, k| h[k] = [] }
      @given = Hash.new { |h, k| h[k] = [] }
    end

    def call
      Agency.transaction do
        @agency.lock!
        desired = desired_rows
        existing = CompanyMembership.where(agency_id: @agency.id).index_by { |row| [ row.user_id, row.company_id ] }

        desired.each { |key, staff| grant(key, staff, existing[key]) }
        existing.each { |key, row| withdraw(row) unless desired.key?(key) || row.revoked? }
      end
      announce
      self
    end

    attr_reader :added, :removed

    private

    def desired_rows
      return {} unless @agency.active?

      live = @agency.attachments.live.pluck(:company_id)
      staff = @agency.agency_memberships.active.to_a
      given = AgencyClientAssignment.where(agency_membership_id: staff.map(&:id))
                                    .pluck(:agency_membership_id, :company_id)
                                    .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }

      staff.each_with_object({}) do |member, rows|
        company_ids = member.all_clients? ? live : live & given.fetch(member.id, [])
        company_ids.each { |company_id| rows[[ member.user_id, company_id ]] = member }
      end
    end

    def grant((user_id, company_id), staff, row)
      row ||= CompanyMembership.find_by(user_id: user_id, company_id: company_id)

      if row.nil?
        create_row(staff, company_id)
      elsif row.agency_id.nil? && !row.revoked?
        nil # a direct member keeps their direct row
      elsif row.agency_id.nil? || row.agency_id == @agency.id
        refresh_row(row, staff)
      end
    end

    def create_row(staff, company_id)
      now = Time.current
      CompanyMembership.create!(
        user_id: staff.user_id, company_id: company_id, agency_id: @agency.id, role: staff.client_role,
        state: "active", invited_at: now, accepted_at: now, onboarding_state: "completed", onboarding_completed_at: now,
        product_tour_a_finished_at: now, product_tour_b_finished_at: now, **profile(staff)
      )
      @added[company_id] << staff.user_id
      @given[staff.user_id] << company_id
    end

    def refresh_row(row, staff)
      was_live = !row.revoked? && row.agency_id == @agency.id
      now = Time.current
      row.assign_attributes(agency_id: @agency.id, role: staff.client_role, **profile(staff))
      unless was_live
        row.assign_attributes(state: "active", accepted_at: now, onboarding_state: "completed",
                              onboarding_completed_at: row.onboarding_completed_at || now,
                              product_tour_a_finished_at: row.product_tour_a_finished_at || now,
                              product_tour_b_finished_at: row.product_tour_b_finished_at || now)
        @added[row.company_id] << staff.user_id
        @given[staff.user_id] << row.company_id
      end
      row.save! if row.changed?
    end

    def profile(staff)
      { position: staff.position, preferred_agent_language: staff.preferred_agent_language,
        runtime_order: staff.runtime_order }
    end

    def withdraw(row)
      row.aasm(:state).fire(:revoke)
      if row.save
        @removed[row.company_id] << row.user_id
      else
        Rails.error.report(RuntimeError.new("agency row #{row.id} not revoked: #{row.errors.full_messages.to_sentence}"),
                           context: { agency_id: @agency.id, company_membership_id: row.id })
      end
    end

    def announce
      company_ids = @added.keys | @removed.keys
      names = User.where(id: (@added.values + @removed.values).flatten.uniq).pluck(:id, :name).to_h
      Company.where(id: company_ids).find_each do |company|
        Notifications.publish("agency.people_changed", subject: @agency, company: company,
                                                       added: names.values_at(*@added[company.id]).compact,
                                                       removed: names.values_at(*@removed[company.id]).compact)
      end
      @given.each do |user_id, company_ids|
        AgencyMailer.clients_given(@agency.id, user_id, company_ids).deliver_later
      end
    end
  end
end

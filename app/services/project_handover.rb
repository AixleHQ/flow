# frozen_string_literal: true

# What the remove-member and leave-company dialogs need to hand a member's
# projects over before the membership is revoked.
class ProjectHandover
  def self.for_company(company, owner: nil)
    for_companies([ company.id ], owner: owner).fetch(company.id)
  end

  # The same answer for several companies in a fixed number of queries, keyed by company id.
  def self.for_companies(company_ids, owner: nil)
    company_ids = company_ids.uniq
    projects = project_rows(company_ids, owner).group_by { |row| row.delete(:company_id) }
    candidates = company_candidate_rows(company_ids).group_by { |row| row.delete(:company_id) }
    heirs = heir_rows(company_ids)

    company_ids.index_with do |id|
      { projects: projects.fetch(id, []), candidates: candidates.fetch(id, []), heir_ids: heirs.fetch(id, []) }
    end
  end

  def self.candidate_rows(users)
    users.order(:name).pluck(:id, :name, :email, "company_memberships.role").map { |row| candidate_row(*row) }
  end

  def self.candidate_row(id, name, email, role)
    { id: id, name: name, email: email, company_admin: CompanyMembership::ADMINISTERING_ROLES.include?(role) }
  end

  # Only projects open to the company's admins get a chosen heir. A private one
  # stays with the member who leaves, and one open to the owners goes to another
  # owner or stays (docs/design/project-visibility.md): neither is listed, so the
  # dialog names no project its reader may not see.
  def self.project_rows(company_ids, owner)
    projects = Project.where(company_id: company_ids).with_visibility(:company_admins).order(:name)
    projects = projects.where(owner_id: owner.id) if owner

    projects.pluck(:company_id, :id, :name, :owner_id).map do |company_id, id, name, owner_id|
      { company_id: company_id, id: id, name: name, owner_id: owner_id }
    end
  end

  # Company#ownership_candidates, for several companies at once.
  def self.company_candidate_rows(company_ids)
    User.not_deleted.joins(:company_memberships).merge(CompanyMembership.active)
        .where(company_memberships: { company_id: company_ids, role: CompanyMembership::OWNERSHIP_CANDIDATE_ROLES })
        .order(:name)
        .pluck("company_memberships.company_id", :id, :name, :email, "company_memberships.role")
        .map { |company_id, *row| { company_id: company_id, **candidate_row(*row) } }
  end

  # CompanyMembership.heir_for's order: the dialog preselects the first of
  # these who is not the member leaving.
  def self.heir_rows(company_ids)
    CompanyMembership.where(company_id: company_ids).active.direct.administering.of_present_users
                     .default_order.pluck(:company_id, :user_id)
                     .group_by(&:first).transform_values { |rows| rows.map(&:last) }
  end

  private_class_method :candidate_row, :project_rows, :company_candidate_rows, :heir_rows
end

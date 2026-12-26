# frozen_string_literal: true

# Without the product_tour flag, Getting started opens at sign-in for every member whose tour is
# pending. A member who already has a project knows the app and counts as having finished the tour.
# A member with none is shown it, even one BackfillProductTourFinished had marked as finished.
class SettleProductTourForExistingMembers < ActiveRecord::Migration[8.1]
  class MigrationMembership < ActiveRecord::Base
    self.table_name = "company_memberships"
  end

  # The access rule of Project.for_user, for the member's own company.
  HAS_PROJECT = <<~SQL.squish
    EXISTS (
      SELECT 1 FROM projects
      WHERE projects.company_id = company_memberships.company_id
        AND (
          projects.owner_id = company_memberships.user_id
          OR (projects.visibility = 'company_admins' AND company_memberships.role IN ('admin', 'owner'))
          OR (projects.visibility = 'company_owners' AND company_memberships.role = 'owner')
          OR EXISTS (
            SELECT 1 FROM project_collaborators
            WHERE project_collaborators.project_id = projects.id
              AND project_collaborators.user_id = company_memberships.user_id
          )
        )
    )
  SQL

  # BackfillProductTourFinished copied the onboarding time; a tour the member finished or turned down
  # has a later one. An agency's staff are given the same mark on purpose and keep it.
  MARKED_BY_BACKFILL = "agency_id IS NULL AND product_tour_a_finished_at = onboarding_completed_at " \
                       "AND product_tour_b_finished_at = onboarding_completed_at"

  def up
    onboarded = MigrationMembership.where.not(onboarding_completed_at: nil)

    finished = onboarded.where(HAS_PROJECT)
                        .where("product_tour_a_finished_at IS NULL OR product_tour_b_finished_at IS NULL")
                        .in_batches(of: 1000)
                        .update_all("product_tour_a_finished_at = COALESCE(product_tour_a_finished_at, onboarding_completed_at), " \
                                    "product_tour_b_finished_at = COALESCE(product_tour_b_finished_at, onboarding_completed_at)")
    reopened = onboarded.where(MARKED_BY_BACKFILL).where.not(HAS_PROJECT)
                        .in_batches(of: 1000)
                        .update_all(product_tour_a_finished_at: nil, product_tour_b_finished_at: nil)

    say "#{finished} members with a project marked as finished, #{reopened} without one shown the tour again"
  end

  def down; end
end

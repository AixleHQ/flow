# frozen_string_literal: true

module Tools
  # The assignee params the board update tools share: assignee_id, assignee_team_id and unassign.
  module TaskAssignment
    ASSIGNMENT_CONFLICT = "Pass one of assignee_id, assignee_team_id or unassign"

    private

    def assignment_conflict? = [ assign?, assign_team?, unassign? ].count(true) > 1

    def assignment_updates
      if unassign? then { "assignee_id" => nil, "assignee_team_id" => nil }
      elsif assign? then { "assignee_id" => params[:assignee_id] }
      elsif assign_team? then { "assignee_team_id" => params[:assignee_team_id] }
      else {}
      end
    end

    def assign? = params[:assignee_id].present?
    def assign_team? = params[:assignee_team_id].present?
    def unassign? = ActiveModel::Type::Boolean.new.cast(params[:unassign]).present?
  end
end

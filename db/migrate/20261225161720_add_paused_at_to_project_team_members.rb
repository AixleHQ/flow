# frozen_string_literal: true

class AddPausedAtToProjectTeamMembers < ActiveRecord::Migration[8.1]
  def change
    add_column :project_team_members, :paused_at, :datetime
  end
end

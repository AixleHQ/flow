# frozen_string_literal: true

class CreateTaskCommentMentions < ActiveRecord::Migration[8.1]
  def change
    create_table :task_comment_mentions do |t|
      t.references :task_comment, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :cascade }
      t.references :project_team, foreign_key: { on_delete: :cascade }
      t.datetime :resolved_at
      t.references :resolved_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :resolved_by_agent
      t.timestamps

      t.check_constraint "num_nonnulls(user_id, project_team_id) = 1", name: "task_comment_mentions_one_target"
      t.index %i[task_comment_id user_id], unique: true, where: "user_id IS NOT NULL",
                                           name: "index_task_comment_mentions_on_comment_and_user"
      t.index %i[task_comment_id project_team_id], unique: true, where: "project_team_id IS NOT NULL",
                                                   name: "index_task_comment_mentions_on_comment_and_team"
    end
  end
end

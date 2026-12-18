# frozen_string_literal: true

module Boards
  # The moves the Column map draws: moves between two columns in a window of
  # days, one arc per pair of columns and actor, and the planned routes of open
  # gates. A transition from or into a deleted column is left out: the map has
  # no node for it.
  class Moves
    WINDOWS = [ 7, 14, 30 ].freeze
    DEFAULT_WINDOW = 14
    RECENT = 5

    # A run's move belongs to its workflow, a person's to "people"; any other
    # move (a gate, a column trigger, an agent outside a run) to "automation".
    KIND_SQL = Arel.sql("CASE WHEN column_transitions.workflow_run_id IS NOT NULL THEN 'workflow' " \
                        "WHEN column_transitions.actor_type = 'human' THEN 'people' ELSE 'automation' END")
    ARC = [ "column_transitions.from_column_id", "column_transitions.to_column_id", KIND_SQL,
            "workflow_runs.workflow_id" ].freeze

    attr_reader :days

    def initialize(project, days: DEFAULT_WINDOW)
      @project = project
      @days = WINDOWS.include?(days.to_i) ? days.to_i : DEFAULT_WINDOW
    end

    def observed
      arcs = scope.group(*ARC)
                  .pluck(*ARC, Arel.sql("COUNT(*)"))
      names = Workflow.where(id: arcs.filter_map { |arc| arc[3] }.uniq).pluck(:id, :name).to_h
      recent = recent_moves
      arcs.map do |from, to, kind, workflow_id, count|
        { from_column_id: from, to_column_id: to, kind: kind, workflow_id: workflow_id,
          workflow_name: names[workflow_id], count: count, recent: recent.fetch([ from, to, kind, workflow_id ], []) }
      end
    end

    def planned
      Gate.pending.joins(:board_task).where(board_tasks: { project_id: @project.id })
          .pluck("board_tasks.board_column_id", :on_pass_column_id, :on_fail_column_id)
          .flat_map { |from, pass, fail| [ [ from, pass, "pass" ], [ from, fail, "fail" ] ] }
          .select { |from, to, _| to && to != from }
          .tally
          .map { |(from, to, outcome), count| { from_column_id: from, to_column_id: to, outcome: outcome, count: count } }
    end

    private

    def scope
      ColumnTransition.joins(:board_task).left_joins(:workflow_run)
                      .where(board_tasks: { project_id: @project.id })
                      .where(created_at: @days.days.ago..)
                      .where.not(from_column_id: nil).where.not(to_column_id: nil)
                      .where("column_transitions.from_column_id <> column_transitions.to_column_id")
    end

    def recent_moves
      ranked = scope.select("column_transitions.id",
                            "ROW_NUMBER() OVER (PARTITION BY #{ARC.join(', ')} " \
                            "ORDER BY column_transitions.created_at DESC) AS rank")
      ids = ColumnTransition.from(ranked, :ranked).where("ranked.rank <= ?", RECENT).pluck("ranked.id")
      ColumnTransition.where(id: ids).includes(:board_task, :actor, :workflow_run).order(created_at: :desc)
                      .group_by { |t| [ t.from_column_id, t.to_column_id, kind_of(t), t.workflow_run&.workflow_id ] }
                      .transform_values do |moves|
                        moves.map do |move|
                          { number: move.board_task.number, title: move.board_task.title,
                            actor: move.actor&.name, at: move.created_at }
                        end
                      end
    end

    def kind_of(transition)
      if transition.workflow_run_id then "workflow"
      elsif transition.actor_type == "human" then "people"
      else "automation"
      end
    end
  end
end

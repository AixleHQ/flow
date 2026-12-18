# frozen_string_literal: true

# Where a waiting session sits in its project's order, where we host
# (docs/design/worker-priorities.md §5, §6.1, §6.2): a class, then a bucket and
# a key that the project's queue order fills in. The admission id breaks every
# tie, so (ORDINARY, 0, 0) is the order of arrival.
#
# Computed from the session's run and board task before the writer lock and
# stored with the admission, so the drain never reads the board. Recomputed
# when the project's order, or a waiting task's column, position or priority,
# changes. Outside SaaS every session keeps (ORDINARY, 0, 0).
class SessionAdmissionKey
  PERSON_WAITING = 0
  MOVED_TO_TOP = 1
  ORDINARY = 2

  # Unset counts as medium.
  TASK_PRIORITY = { "critical" => 0, "high" => 1, "medium" => 2, "low" => 3 }.freeze
  # Under furthest along first, a session with no board task goes after every
  # session that has one.
  NO_TASK = 32_767

  ARRIVAL = { order_bucket: 0, order_key: 0 }.freeze

  class << self
    def for(session)
      return { queue_class: ORDINARY, **ARRIVAL } unless Deployment.saas? && session.project
      return { queue_class: PERSON_WAITING, **ARRIVAL } if session.agent_session?

      { queue_class: ORDINARY, **placement(session, session.project.queue_order) }
    end

    # Puts the project's waiting sessions where its current order and its
    # board say. A session a person waits on, or one moved to top, keeps its
    # place above the order.
    def recompute!(project)
      return unless Deployment.saas?

      waiting = SessionAdmission.queued.where(queue_class: ORDINARY)
                                .joins(:session_admission_pool)
                                .where(session_admission_pools: { key: "project:#{project.id}" })
      return unless waiting.exists?

      ranks = column_ranks(project) if project.queue_order == "furthest_along"
      SessionAdmissionService.transaction do
        moved = waiting.includes(terminal_session: { step_run: { workflow_run: :board_task } }).filter_map do |admission|
          place = placement(admission.terminal_session, project.queue_order, ranks)
          [ admission.id, place ] if place != { order_bucket: admission.order_bucket, order_key: admission.order_key }
        end
        write_placements(moved)
      end
    end

    def move_to_top_key(now = Time.current) = { queue_class: MOVED_TO_TOP, order_bucket: 0, order_key: -milliseconds(now) }

    private

    def placement(session, order, ranks = nil)
      run = session.step_run&.workflow_run
      task = run&.board_task
      work = milliseconds(task&.created_at || run&.created_at || session.created_at)

      case order.to_s
      when "oldest_work" then { order_bucket: 0, order_key: work }
      when "furthest_along"
        return { order_bucket: NO_TASK, order_key: work } unless task

        ranks ||= column_ranks(session.project)
        { order_bucket: -ranks.fetch(task.board_column_id, 0), order_key: task.position }
      when "task_priority" then { order_bucket: TASK_PRIORITY.fetch(task&.priority.to_s, 2), order_key: work }
      else ARRIVAL
      end
    end

    def write_placements(moved)
      return if moved.empty?

      columns = %i[order_bucket order_key].index_with do |column|
        moved.reduce(Arel::Nodes::Case.new(SessionAdmission.arel_table[:id])) do |cases, (admission_id, place)|
          cases.when(admission_id).then(place[column])
        end
      end
      SessionAdmission.where(id: moved.map(&:first)).update_all(columns)
    end

    def column_ranks(project)
      project.board_columns.in_project_order.pluck(:id).each.with_index(1).to_h
    end

    def milliseconds(time) = (time.to_f * 1000).to_i
  end
end

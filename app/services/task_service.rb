# frozen_string_literal: true

class TaskService
  BULK_ACTIONS = %i[delete archive unarchive move_to_column set_priority set_assignee add_tag].freeze

  class << self
    # `params[:fields]` (field key => value) sets the task's field values.
    # `start_column_workflow: false` creates the task without starting its column's auto workflow,
    # as in #move. An agent's change passes `actor_type: :agent` and the `agent_name` the Inbox shows.
    def create(project:, params:, actor:, actor_type: :human, agent_name: nil, start_column_workflow: true)
      require_agent_name!(actor_type, agent_name)
      attrs = params.to_h.with_indifferent_access
      fields = attrs.delete(:fields)
      task = project.board_tasks.build(attrs)
      task.assign_fields(fields) unless fields.nil?
      task.created_by = actor if actor.is_a?(User)

      pending_event = nil
      saved = false
      ActiveRecord::Base.transaction do
        saved = task.save
        raise ActiveRecord::Rollback unless saved
        # Record the auto-trigger event atomically with the task so a crash can't
        # leave the task created but the trigger lost (it is dispatched below).
        if start_column_workflow
          pending_event = record_pending_auto_trigger(task: task, column: task.board_column, actor: actor)
        end
      end
      return task unless saved

      record_activity(project, :task_created, actor, task: task, actor_type: actor_type,
        metadata: { title: task.title, task_type: task.task_type })
      announce_assignment(task, before: [ nil, nil ], actor: notification_actor(actor, actor_type), agent_name: agent_name)
      TriggerEngine.dispatch_pending(pending_event) if pending_event

      task
    end

    # A column change is a MOVE, not an attribute write. It has to record a
    # ColumnTransition, log task_moved, and fire the column's auto-trigger — and
    # `board_column_id` is a permitted attribute on the task endpoint, so without
    # routing it through #move an ordinary PATCH relocates the card while
    # silently skipping all three. Everything else still saves in one write, so
    # a request that renames a task AND moves it produces one task_updated for
    # the rename and one task_moved for the move.
    #
    # `params[:fields]` merges into the task's field values: a key left out keeps its value,
    # nil or "" clears it. The row is locked and re-read first, so two writers setting
    # different fields at once both land.
    def update(task:, params:, actor:, actor_type: :human, agent_name: nil)
      require_agent_name!(actor_type, agent_name)
      attrs = (params.respond_to?(:to_unsafe_h) ? params.to_h : params).with_indifferent_access
      fields = attrs.delete(:fields)
      to_column = extract_move_target(task, attrs)
      before = [ task.assignee_id, task.assignee_team_id ]

      changes = nil
      saved = ActiveRecord::Base.transaction do
        task.lock! unless fields.nil?
        task.assign_attributes(attrs)
        task.assign_fields(fields) unless fields.nil?
        changes = task.changes.except("updated_at")
        task.save
      end
      return task unless saved

      if changes.any?
        record_activity(task.project, :task_updated, actor, task: task, actor_type: actor_type,
          metadata: { changes: changes })
      end
      announce_assignment(task, before: before, actor: notification_actor(actor, actor_type), agent_name: agent_name)
      return task if to_column.nil?

      move(task: task, to_column: to_column, actor: actor, actor_type: actor_type)
    end

    def archive(task:, actor:, actor_type: :human)
      return task if task.archived?

      if task.update(archived_at: Time.current)
        record_activity(task.project, :task_archived, actor, task: task, metadata: { title: task.title }, actor_type: actor_type)
      end

      task
    end

    def unarchive(task:, actor:, actor_type: :human)
      return task unless task.archived?

      if task.update(archived_at: nil)
        record_activity(task.project, :task_unarchived, actor, task: task, metadata: { title: task.title }, actor_type: actor_type)
      end

      task
    end

    def destroy(task:, actor:)
      title = task.title
      project = task.project
      column_id = task.board_column_id

      if task.destroy
        record_activity(project, :task_deleted, actor, metadata: { title: title })
        BoardRefresh.request_columns(column_id)
      end

      task
    end

    # `start_column_workflow: false` moves the card without starting the auto
    # workflow of the column it enters: a draft's test run must not set live
    # workflows going (docs/design/workflow-drafts.md).
    def move(task:, to_column:, position: nil, actor:, actor_type: :human, start_column_workflow: true, workflow_run: nil)
      from_column = task.board_column

      pending_event = nil
      ActiveRecord::Base.transaction do
        pending_event = place(task, from_column, to_column, position: position, actor: actor,
                                                            start_column_workflow: start_column_workflow)
      end
      announce_move(task, from_column, to_column, pending_event, actor: actor, actor_type: actor_type,
                                                                  workflow_run: workflow_run)

      task.reload
    end

    def bulk_action(action:, tasks:, actor:, to_column: nil, extra_params: {})
      succeeded = []
      skipped   = []

      active_run_task_ids = WorkflowRun.active
                                       .where(board_task_id: tasks.select(:id))
                                       .distinct.pluck(:board_task_id).to_set

      tasks.each do |task|
        if action != :unarchive && active_run_task_ids.include?(task.id)
          skipped << { task_id: task.id, reason: "active_run" }
          next
        end

        case action
        when :delete        then destroy(task: task, actor: actor)
        when :archive       then archive(task: task, actor: actor)
        when :unarchive     then unarchive(task: task, actor: actor)
        when :move_to_column then move(task: task, to_column: to_column, actor: actor)
        when :set_priority  then task.update!(priority: extra_params[:priority])
        when :set_assignee  then assign!(task, extra_params, actor)
        when :add_tag       then task.with_lock { task.update!(tags: (task.tags + [ extra_params[:tag] ]).uniq) }
        end

        succeeded << task.id
      rescue => e
        Rails.logger.warn("[TaskService] bulk_action #{action} failed for task #{task.id}: #{e.message}")
        skipped << { task_id: task.id, reason: "error" }
      end

      { succeeded: succeeded, skipped: skipped }
    end

    def add_comment(task:, params:, actor:, actor_type: :human, agent_name: nil)
      require_agent_name!(actor_type, agent_name)
      comment = task.task_comments.build(params)
      comment.author = actor
      comment.author_type = actor_type

      if comment.save
        record_activity(task.project, :comment_added, actor, task: task, actor_type: actor_type,
          metadata: { tag: comment.tags&.first, preview: comment_preview(comment) })
        TaskComments::Mentions.sync(comment, actor: notification_actor(actor, actor_type), agent_name: agent_name)
        TaskComments::Mentions.answer_by(comment)
        announce_comment(comment, actor: notification_actor(actor, actor_type), agent_name: agent_name)
      end

      comment
    end

    # Tells whoever a task was just given to. `before` is its [assignee_id, assignee_team_id]
    # before the change. An agent's change has no `actor`: it names the agent instead, and the
    # person whose run the agent works in hears about it too.
    def announce_assignment(task, before:, actor:, agent_name: nil)
      after = [ task.assignee_id, task.assignee_team_id ]
      return if after == before || after.none?

      Notifications.publish("task.assigned", subject: task, project: task.project, actor: actor,
                                             assignee_id: task.assignee_id, assignee_team_id: task.assignee_team_id,
                                             agent_name: agent_name)
    end

    def announce_comment(comment, actor:, agent_name: nil)
      task = comment.board_task
      Notifications.publish("task.commented", subject: task, project: task.project, actor: actor,
                                              comment_id: comment.id, agent_name: agent_name)
    end

    def update_comment(task:, comment:, params:, actor:)
      if comment.update(params)
        record_activity(task.project, :comment_updated, actor, task: task,
          metadata: { tag: comment.tags&.first, preview: comment_preview(comment) })
        TaskComments::Mentions.sync(comment, actor: actor)
      end

      comment
    end

    def destroy_comment(task:, comment:, actor:)
      if comment.destroy
        record_activity(task.project, :comment_deleted, actor, task: task,
          metadata: { tag: comment.tags&.first, preview: comment_preview(comment) })
      end

      comment
    end

    def add_asset(task:, params:, actor:, actor_type: :human)
      asset = task.task_assets.build(params)
      asset.author = actor
      asset.author_type = actor_type
      asset.source = :agent if actor_type.to_s == "agent" && !(params.key?(:source) || params.key?("source"))

      if asset.save
        record_activity(task.project, :asset_attached, actor, task: task, actor_type: actor_type,
          metadata: { name: asset.name, content_type: asset.file&.metadata&.dig("mime_type") })
      end

      asset
    end

    # Adds or removes one tag on a BoardTask or TaskComment. The tags are re-read under the row lock,
    # as bulk add_tag does, so two concurrent edits both land.
    def change_tag(entity:, tag:, action:, actor:, actor_type: :human)
      changes = nil
      entity.with_lock do
        before = entity.tags || []
        after = action.to_s == "add" ? (before + [ tag ]).uniq : before - [ tag ]
        next if after == before

        entity.update!(tags: after)
        changes = { "tags" => [ before, after ] }
      end
      return entity unless changes

      if entity.is_a?(TaskComment)
        task = entity.board_task
        record_activity(task.project, :comment_updated, actor, task: task, actor_type: actor_type,
          metadata: { tag: entity.tags&.first, preview: comment_preview(entity) })
      else
        record_activity(entity.project, :task_updated, actor, task: entity, actor_type: actor_type,
          metadata: { changes: changes })
      end
      entity
    end

    def destroy_asset(task:, asset:, actor:)
      asset.destroy
    end

    # `runner_id:` is a launch-time pick, as in WorkflowService.enqueue; left
    # out, the run takes its workflow's runner.
    def trigger_workflow(task:, binding:, actor:, runner_id: WorkflowService::RUNNER_NOT_PICKED)
      unless [ :manual, :auto ].include?(binding&.trigger_mode&.to_sym)
        return { error: "No workflow binding on current column" }
      end

      if task.workflow_runs.active.exists?
        return { error: "Active workflow run already exists for this task" }
      end

      data = { "workflow_id" => binding.workflow_id, "column_id" => task.board_column_id,
               "requested_by_id" => actor&.id, "team_id" => task.assignee_team_id }.compact
      data["runner_id"] = runner_id unless runner_id.equal?(WorkflowService::RUNNER_NOT_PICKED)

      event = TriggerEngine.record_event(
        event_type: TriggerEngine::MANUAL_EVENT_TYPE,
        source: "manual",
        subject: task.id,
        data: data,
        project: task.project,
        board_task: task,
        actor: run_owner_for(task, requested_by: actor),
        relay_state: "pending"
      )

      run = TriggerEngine.dispatch_pending(event).first
      return run if run&.persisted?

      { error: run&.errors&.full_messages&.to_sentence.presence || "Workflow could not be started" }
    end

    # Returns true if THIS call performed the transition, false if the gate was
    # already terminal (see with_pending_gate).
    def resolve_gate(gate:, resolution_data: {})
      settlement = nil

      transitioned = with_pending_gate(gate) do
        gate.update!(
          status: :resolved,
          resolved_at: Time.current,
          resolution_data: resolution_data
        )
        settlement = settle_gates(gate.board_task, actor: gate.creator)
      end

      finish_settlement(settlement)
      transitioned
    end

    # Resolve a gate from a reconciliation probe rather than from its webhook.
    # Identical to resolve_gate — same transition, same auto-trigger — plus a
    # board activity, because a gate that resolved without its webhook is exactly
    # the case an operator needs to be able to see after the fact.
    #
    # Returns false without recording anything when the gate reached a terminal
    # state while the provider was being probed: the winner already recorded its
    # own outcome, and a second activity row would claim this sweep did the work.
    def resolve_gate_by_reconciliation(gate:, resolution_data:)
      task = gate.board_task
      return false unless resolve_gate(gate: gate, resolution_data: resolution_data)

      record_activity(task.project, :gate_reconciled, gate.creator, task: task, actor_type: :system,
        metadata: { gate_id: gate.id, gate_type: gate.gate_type.to_s,
                    conclusion: gate.reload.conclusion, source: gate.source })
      true
    end

    # End a gate's wait without a provider verdict: nothing can resolve it (its
    # run/repository is unreadable) or its TTL ran out while CI was still going.
    #
    # A stale gate stops blocking the column auto-trigger — leaving it pending is
    # what wedged tasks forever — but it is never recorded as a pass. The reason
    # goes on the gate (`diagnostic_reason`, surfaced on the card), into its
    # resolution_data as `outcome: "stale"`, and onto the board activity feed, so
    # the bypass is documented rather than silent.
    #
    # Returns true if THIS call staled the gate, false if it was already terminal —
    # a provider verdict that landed while we were probing MUST NOT be overwritten
    # by "we do not know".
    def mark_gate_stale(gate:, reason:, detail: nil, now: Time.current)
      task = gate.board_task
      settlement = nil

      transitioned = with_pending_gate(gate) do
        gate.update!(
          status: :stale,
          diagnostic_reason: reason,
          resolution_data: gate.resolution_data.merge({
            "outcome" => "stale",
            "reason" => reason,
            "detail" => detail,
            "source" => "reconciliation",
            "stale_at" => now.utc.iso8601
          }.compact)
        )
        settlement = settle_gates(task, actor: gate.creator)
      end

      return false unless transitioned

      record_activity(task.project, :gate_stale, gate.creator, task: task, actor_type: :system,
        metadata: { gate_id: gate.id, gate_type: gate.gate_type.to_s,
                    reason: reason, detail: detail, source: gate.source })

      finish_settlement(settlement)
      true
    end

    # Delete a gate, re-evaluating the column auto-trigger ONLY when the gate was
    # still pending.
    #
    # A terminal gate (`resolved` or `stale`) already stopped blocking the column
    # and had its auto-trigger evaluated and dispatched at transition time. The
    # row that stays behind is an audit record, so deleting it releases nothing —
    # re-evaluating here would dispatch the same column workflow a second time
    # (record_pending_auto_trigger does not guard against an already-active run).
    #
    # The status is re-read under the row lock, the same compare-and-set idiom as
    # with_pending_gate: a webhook or the reconciliation sweep can take the gate
    # terminal between load and delete, and that writer dispatches the trigger.
    def remove_gate(gate:, actor:)
      task = gate.board_task

      settlement = nil
      ActiveRecord::Base.transaction do
        was_pending = gate.lock!.pending?
        gate.destroy!
        settlement = settle_gates(task, actor: actor) if was_pending
      end

      finish_settlement(settlement)
    end

    # Record a pending column-trigger event and dispatch it inline. A convenience
    # wrapper around the in-transaction outbox path for callers that auto-trigger
    # outside a domain transaction (and for tests). Returns the WorkflowRun or nil.
    def check_auto_trigger(task:, column:, actor:)
      event = record_pending_auto_trigger(task: task, column: column, actor: actor)
      TriggerEngine.dispatch_pending(event).first if event
    rescue StandardError => e
      Rails.logger.error("[TaskService] Auto-trigger failed: #{e.message}")
      nil
    end

    # Apply the auto-trigger guards and, if they pass, record a pending
    # column-trigger event (the transactional-outbox row). Returns the recorded
    # TriggerEvent or nil. MUST be called inside the producer's transaction so the
    # event commits atomically with the domain write; the caller dispatches it
    # after the transaction commits (and OutboxRelay recovers it on a crash).
    #
    # No rescue here on purpose: a failure to record must roll the whole
    # transaction back (atomic-or-nothing), not silently drop the trigger while
    # committing the domain write. The out-of-transaction check_auto_trigger
    # wrapper above is where best-effort error handling lives.
    #
    # The remaining guards are deliberate and self-clearing, and nothing else
    # may be added that isn't: an auto-trigger that stops firing and never
    # resumes is indistinguishable from a broken board.
    #   • trigger_mode — configuration. Manual means manual.
    #   • a pending gate — the task is waiting on a precondition (CI, approval).
    #     Gates carry a TTL and are reconciled, so this clears itself.
    #   • the binding's cooldown_seconds — the same card entering the column
    #     again that soon (a drag that bounces, a double drop) does not start a
    #     second run. Per card, so moving several cards at once starts them all.
    #
    # A third guard used to latch on "the workflow's most recent run in this
    # project failed with quota_exceeded", meant to stop a stampede of runs
    # against an exhausted vendor account. It never expired: one quota failure
    # disabled the column permanently, silently, until somebody happened to start
    # a successful run by hand — and vendor quotas reset on their own, so the
    # condition it latched on was gone within hours anyway. A run that hits a
    # quota now fails with failure_reason: "quota_exceeded", which is visible on
    # the run and does not poison the next move.
    def record_pending_auto_trigger(task:, column:, actor:)
      binding = column.column_workflow_binding
      return nil unless binding&.trigger_mode&.to_sym == :auto
      return nil if task.gates.pending.exists?
      return nil if triggered_within_cooldown?(binding, task)

      TriggerEngine.record_column_trigger(
        binding: binding, task: task,
        actor: run_owner_for(task, requested_by: actor), requested_by: actor
      )
    end

    # Can this account actually carry a run here? Three ways it cannot:
    #
    #   - no active membership in the company — it is not theirs to run;
    #   - the viewer role — the platform refuses to let a viewer launch a session
    #     at all, so attributing a run to one smuggles in work they could not
    #     have started themselves;
    #   - no agent credential in that company — and this one is the reason the
    #     check exists rather than trusting the assignee blindly. A nil
    #     credential is not an error anywhere downstream: SessionContextService
    #     writes credentials only `if credential.present?`, so the container
    #     comes up with nothing to authenticate as and the step dies with
    #     whatever the CLI says about being logged out. Handing a run to someone
    #     who never connected an agent would trade a wrong-account run for a
    #     silently broken one.
    #
    # Note the residual case this does NOT cover: a candidate who holds some
    # credential but not the runtime the step pins (`required_agent_runtime`)
    # still lands on a nil credential. That is pre-existing — it bites any run
    # whose owner lacks the pinned runtime — and resolving it here would mean a
    # second copy of SessionService's runtime cascade.
    def can_own_runs_in?(candidate, company_id)
      membership = candidate.company_memberships.active.find_by(company_id: company_id)
      return false if membership.nil? || membership.viewer?

      AgentCredential.usable_by(membership).exists?
    end

    private

    def comment_preview(comment) = TaskComments::Mentions.plain(comment.body).truncate(100)

    # An agent's change notifies with no actor and names the agent, so the session's user,
    # who is the activity's actor, still hears about it (see announce_assignment).
    def notification_actor(actor, actor_type) = actor_type.to_s == "agent" ? nil : actor

    def require_agent_name!(actor_type, agent_name)
      raise ArgumentError, "agent_name is required for an agent's change" if actor_type.to_s == "agent" && agent_name.blank?
    end

    def triggered_within_cooldown?(binding, task)
      return false unless binding.cooldown_seconds.to_i.positive?

      TriggerEvent.where(event_type: TriggerEngine::COLUMN_EVENT_TYPE, board_task_id: task.id,
                         source: "column_workflow_binding:#{binding.id}")
                  .exists?(created_at: binding.cooldown_seconds.seconds.ago..)
    end

    # Pulls `board_column_id` out of an update's attributes when it names a
    # DIFFERENT column of this task's project — that is a move, and #update hands
    # it to #move once the rest of the write has landed. Anything else (blank,
    # the column the task is already in, or a column of another project) is left
    # in the attributes, so the model's own `column_in_project` validation still
    # rejects a foreign column instead of it being dropped here.
    def extract_move_target(task, attrs)
      column_id = attrs[:board_column_id]
      return nil if column_id.blank? || column_id.to_i == task.board_column_id

      column = task.project.board_columns.find_by(id: column_id)
      attrs.delete(:board_column_id) if column
      column
    end

    # Compare-and-set for a gate's one-way `pending` → terminal transition. Takes a
    # row lock, RE-READS the status inside it, and yields only while the gate is
    # still pending; the block therefore runs at most once across every writer.
    # Same idiom as TriggerEngine#fire_workflow's `dispatch.with_lock`.
    #
    # Three writers race for a CI gate: its webhook delivery, the reconciliation
    # sweep, and a second sweeper (Temporal retries an activity, `overlap: skip`
    # only bounds the schedule). Without this, a webhook's `failure` could be
    # overwritten by the sweep's `stale` at TTL, and each redundant winner would
    # emit its own activity row and dispatch the column auto-trigger again.
    #
    # `with_lock` opens the transaction, so the caller's domain write and the
    # auto-trigger outbox row it records still commit atomically. Returns whether
    # the block ran; a gate deleted from under us counts as lost, not as an error.
    def with_pending_gate(gate)
      gate.with_lock do
        next false unless gate.pending?

        yield
        true
      end
    rescue ActiveRecord::RecordNotFound
      false
    end


    # WHO a launched run belongs to — which is not the same question as who was
    # allowed to launch it.
    #
    # `run.user` is what the run SPENDS: SessionService.create_for_workflow_step
    # reads it to choose the agent credential, the agent runtime and the model,
    # so it decides which account executes the work and which one is billed. The
    # work on a card belongs to the person the card is assigned to, so that is
    # who owns its runs.
    #
    # Which is why the person who ACTED is the wrong answer even when there is
    # one: whoever pressed Run, or dragged the card into an automated column, may
    # simply have been tidying the board. Moving somebody else's card is an act of
    # housekeeping; the work it kicks off is still theirs.
    #
    # This also has to hold because the agent side acts as the run's owner: the
    # session tools record their actor as `session.user`
    # (InternalTools::Base#session_user), a copy of the run's user made when the
    # step's session was created. A run owned by the wrong account therefore has
    # an agent that moves cards as that account, firing more runs owned by it,
    # whose agents do the same — so one wrong owner does not stay one wrong run,
    # it walks the board. A move by the agent passes `session.user` as
    # `requested_by`, so the fallback below is the session's user.
    #
    # Resolving ownership in ONE place is what keeps every entry point (the
    # card's Run button, the personal MCP tool, a column auto-trigger) from
    # having to get it right separately.
    #
    # `requested_by` remains the fallback for an unassigned card, and every
    # caller records it in the event's data, so "who asked" is never lost. A card
    # assigned to a team has no assignee here: its callers record the team, and
    # the run goes to the member ProjectTeams::Picker chooses at launch.
    def run_owner_for(task, requested_by:)
      assignee = task.assignee
      assignee && can_own_runs?(assignee, task) ? assignee : requested_by
    end

    def can_own_runs?(candidate, task)
      company_id = task.project&.company_id
      company_id.present? && can_own_runs_in?(candidate, company_id)
    end

    def assign!(task, extra_params, actor)
      before = [ task.assignee_id, task.assignee_team_id ]
      task.update!(assignee_id: extra_params[:assignee_id], assignee_team_id: extra_params[:assignee_team_id])
      announce_assignment(task, before: before, actor: actor)
    end

    # Positions are renumbered per column with no unique index behind them, so two
    # moves into one column at once duplicated a position. Moves take the columns
    # they touch in id order (no deadlock between opposite moves), then the task.
    # Returns the auto-trigger event to dispatch once the caller's transaction commits.
    def place(task, from_column, to_column, position:, actor:, start_column_workflow:)
      column_changed = from_column.id != to_column.id
      [ from_column, to_column ].uniq.sort_by(&:id).each(&:lock!)
      task.lock!

      if position
        if column_changed
          insert_at_position(to_column, task, position)
        else
          reorder_within_column(to_column, task, task.position, position)
        end
      end

      new_pos = position || (to_column.board_tasks.maximum(:position).to_i + 1)
      task.update!(board_column: to_column, position: new_pos)

      record_pending_auto_trigger(task: task, column: to_column, actor: actor) if column_changed && start_column_workflow
    end

    def announce_move(task, from_column, to_column, pending_event, actor:, actor_type:, activity: {}, workflow_run: nil)
      return if from_column.id == to_column.id

      ColumnTransition.create!(
        board_task: task, from_column: from_column, to_column: to_column,
        actor: actor, actor_type: actor_type, workflow_run: workflow_run
      )
      BoardRefresh.request_columns(from_column, to_column)
      record_activity(task.project, :task_moved, actor, task: task, actor_type: activity.fetch(:actor_type, actor_type),
        metadata: { from_column: from_column.name, to_column: to_column.name }.merge(activity.fetch(:metadata, {})))
      TriggerEngine.dispatch_pending(pending_event) if pending_event
    end

    # A task acts on its gates once none of them is pending. The gates that ended
    # since it last did decide together: a failed or stale one outweighs a pass,
    # and the latest gate on the deciding side that names a column (`on_pass` /
    # `on_fail`) sends the task there, where that column's workflow starts. When no
    # gate names one, or names the column the task is already in, the task stays
    # and its column's workflow runs again.
    #
    # Runs inside the transaction that ended the gate. The task's column is locked
    # before the task, the order `place` takes them in, so two gates ending at once
    # settle one after the other and the second sees the first as ended.
    def settle_gates(task, actor:)
      task.board_column.lock!
      task.lock!
      return nil if task.gates.pending.exists?

      round = task.gates.unsettled.includes(:on_pass_column, :on_fail_column).order(:updated_at, :id).to_a
      task.gates.unsettled.update_all(settled_at: Time.current)

      failed = round.reject(&:passed?)
      deciding = (failed.presence || round).reverse.find(&:outcome_column)
      from_column = task.board_column
      to_column = deciding&.outcome_column
      if to_column.nil? || to_column.id == from_column.id
        return { event: record_pending_auto_trigger(task: task, column: from_column, actor: actor) }
      end

      # A gate a draft's test run set moves the card but starts no live workflow,
      # as board_move_task does in one (docs/design/workflow-drafts.md).
      event = place(task, from_column, to_column, position: nil, actor: actor,
                                                  start_column_workflow: !deciding.metadata["draft_test"])
      { event: event, move: { task: task, from_column: from_column, to_column: to_column, actor: actor,
                              gate: deciding, outcome: failed.any? ? "failed" : "passed" } }
    end

    def finish_settlement(settlement)
      return unless settlement

      move = settlement[:move]
      unless move
        TriggerEngine.dispatch_pending(settlement[:event]) if settlement[:event]
        return
      end

      announce_move(move[:task], move[:from_column], move[:to_column], settlement[:event],
        actor: move[:actor], actor_type: :gate, workflow_run: WorkflowRun.find_by(id: move[:gate].metadata["run_id"]),
        activity: { actor_type: :system,
                    metadata: { gate_id: move[:gate].id, gate_type: move[:gate].gate_type.to_s,
                                outcome: move[:outcome] } })
    end

    def record_activity(project, event_type, actor, task: nil, metadata: {}, actor_type: :human)
      BoardActivity.create!(
        project: project, board_task: task, event_type: event_type,
        actor: actor, actor_type: actor_type, metadata: metadata
      )
      task ? BoardRefresh.request_columns(task.board_column_id) : BoardRefresh.request_project(project)
    rescue StandardError => e
      Rails.logger.warn("[TaskService] Failed to record activity #{event_type}: #{e.message}")
    end

    def insert_at_position(target_column, task, position)
      target_column.board_tasks
        .where.not(id: task.id)
        .where("position >= ?", position)
        .update_all("position = position + 1")
    end

    def reorder_within_column(target_column, task, old_pos, new_pos)
      if old_pos < new_pos
        target_column.board_tasks
          .where.not(id: task.id)
          .where("position > ? AND position <= ?", old_pos, new_pos)
          .update_all("position = position - 1")
      elsif old_pos > new_pos
        target_column.board_tasks
          .where.not(id: task.id)
          .where("position >= ? AND position < ?", new_pos, old_pos)
          .update_all("position = position + 1")
      end
    end
  end
end

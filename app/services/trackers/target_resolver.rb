# frozen_string_literal: true

module Trackers
  # Which of a session's trackers a tool call acts on (docs/design/task-tracker-integrations.md §7.2,
  # docs/design/session-trackers.md §6.2). It reads only the session's tracker set, never the
  # project's trackers. Deterministic: row order never decides, a run started by a tracker never
  # falls back to another one, and the project's primary is used only when it is in the set.
  class TargetResolver
    # `trackers:` is the session's set (`session.trackers`).
    def initialize(project:, workflow_run: nil, trackers: [])
      @project = project
      @workflow_run = workflow_run
      @trackers = trackers.to_a.sort_by(&:id)
    end

    def resolve!(requested: nil, ref: nil)
      raise Error.new("This tool needs a project", code: "no_project") if @project.nil?

      return explicit!(requested) if requested.present?
      return pinned! if pinned_id

      owner = owner_of(ref)
      return owner if owner

      default_tracker || ambiguous!(usable)
    end

    # The tracker used when no `tracker` and no issue reference is given: the run's tracker when it
    # has one (and nil when that one is not usable, as `resolve!` refuses rather than falls back),
    # else the primary when it is in the set and usable, else the only usable tracker of the set.
    # Nil when none of them applies. This is what `tracker_list` marks as `default`.
    def default_tracker
      return usable.find { |t| t.id == pinned_id.to_i } if pinned_id

      usable.find(&:primary?) || (usable.one? ? usable.first : nil)
    end

    private

    attr_reader :trackers

    def usable
      @usable ||= trackers.select(&:usable?)
    end

    def handles
      trackers.map(&:handle)
    end

    def explicit!(requested)
      value = requested.to_s.strip.downcase
      tracker = trackers.find { |t| t.handle == value || t.id.to_s == value }
      unless tracker
        # Does not say whether another tracker of the project has that handle.
        raise Error.new("Tracker '#{requested}' is not attached to this session — tracker_list shows the ones that are",
                        code: "tracker_not_attached", details: { trackers: handles })
      end

      usable!(tracker)
    end

    def pinned_id
      @workflow_run&.shared_context.to_h.dig("tracker", "project_tracker_id")
    end

    def pinned_tracker
      trackers.find { |t| t.id == pinned_id.to_i } if pinned_id
    end

    def pinned!
      tracker = pinned_tracker
      unless tracker&.usable?
        raise Error.new("The tracker this run was started from is no longer connected", code: "tracker_unavailable")
      end

      tracker
    end

    def owner_of(ref)
      return if ref.blank?

      owners = usable.select { |t| t.tracker_provider.owns_reference?(t.external_scope_id, ref) }
      owners.first if owners.one?
    end

    def usable!(tracker)
      return tracker if tracker.usable?

      raise Error.new("Tracker '#{tracker.handle}' is not usable right now — its connection is not active",
                      code: "tracker_unavailable")
    end

    def ambiguous!(usable)
      raise Error.new("No tracker is attached to this session", code: "no_tracker") if usable.empty?

      names = usable.map(&:handle)
      raise Error.new("This session has several trackers and none of them is primary — pass `tracker`: #{names.join(', ')}",
                      code: "tracker_required", details: { trackers: names })
    end
  end
end

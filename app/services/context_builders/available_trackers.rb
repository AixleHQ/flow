# frozen_string_literal: true

module ContextBuilders
  # (Named AvailableTrackers, not Trackers: inside ContextBuilders a `Trackers` class would shadow
  # the ::Trackers namespace that TrackerContext reads.)
  #
  # Tells the agent which trackers the tracker_* tools may work with (docs/design/session-trackers.md
  # §5.2): handle, provider, external project and access, so it can pass the handle as `tracker`.
  # Nothing secret: no credentials and no URLs. When tracker tools are attached but the set is
  # empty, it says so instead of leaving the agent to find out from an error.
  class AvailableTrackers < Base
    def applicable?
      session.trackers.exists? || tracker_tools_without_trackers?
    end

    def build
      [ section(tag: "available-trackers", priority: :info, content: lines.join("\n")) ]
    end

    private

    def listed
      @listed ||= session.trackers.order(:id).to_a
    end

    def default
      @default ||= ::Trackers::TargetResolver.new(project: session.project, workflow_run: session.step_run&.workflow_run,
                                                  trackers: listed).default_tracker
    end

    def lines
      return empty_lines if listed.empty?

      rows = [ "## Available Trackers", "", "| Handle | Provider | Project | Access | Default |", "|---|---|---|---|---|" ]
      listed.each do |tracker|
        rows << "| #{cell(tracker.handle)} | #{tracker.provider} | #{cell(tracker.external_scope_id)} | " \
                "#{tracker.access} | #{tracker == default ? 'yes' : ''} |"
      end
      rows << ""
      rows << "Pass the **handle** as `tracker` to the tracker_* tools."
    end

    def empty_lines
      [ "## Available Trackers", "",
        "No tracker is attached to this session, so the tracker_* tools find none. Attach one to the workflow, the " \
        "step or the session." ]
    end

    # The tools are served only with a usable tracker in the set (Tools::Context), so this is the
    # case where the set is empty yet the tools were attached. Like the trackers, the tools are read
    # as the session was started with them (SessionService#attach_resolved_resources), not recomputed
    # from a config that may have changed since.
    def tracker_tools_without_trackers?
      return @tracker_tools_without_trackers if defined?(@tracker_tools_without_trackers)

      @tracker_tools_without_trackers = session.tools.where(requires_integration: ::Trackers::CAPABILITY).exists?
    end

    def cell(text)
      text.to_s.gsub("|", "\\|").tr("\n", " ")
    end
  end
end

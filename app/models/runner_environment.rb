# frozen_string_literal: true

# One place a runner executes sessions (docs/design/agent-runtimes/DESIGN.md
# §2.2). In v1 so far the only entry path is a `manual` machine registering
# through the runner gateway (§5.2), which creates the row `registered`;
# unregistering marks it `gone`. A machine whose `env.reset` failed after a
# session, whose check-in reported missing prerequisites or whose refresh token
# was reused (Runners::Interface.refresh!) is `failed` (`Adapter#fail!`),
# with the reason in `state_reason`, and takes no session. `failed` is final:
# its credentials stop working, and it leaves by a Revoke (`gone`) and is
# registered again with Add machine. A session's outcome never fails a machine.
# The states and their events are RunnerEnvironmentStateMachine's; the provisioned
# arm (`provisioning`, `booting`, `idle`, `tearing_down`) is for environments the
# platform creates, `origin: allocated` (runner-coder.md §6).
#
# `current_session` is the session that holds the machine (Runners::Core::Allocation):
# an in-service machine (`registered` or `idle`) without one is free. It is
# cleared once the machine has been reset after the session, and when it fails
# or is torn down.
#
# `last_heartbeat_at` is the last time the platform heard from the machine
# (Runners::Interface.record_liveness!): its polls, and its heartbeats while it runs an
# op (§6.7). An in-service machine heard within ONLINE_WINDOW is online; any
# other is offline and takes no new session (Runners::Core::Allocation).
#
# `first_seen_ip` is the address the machine registered from, recorded once, and
# `created_by` the user who minted its registration token ("Add machine"). A
# machine registered before they were recorded has neither (§12.2).
#
# `auto_update` is false for a machine configured with `aixle-runner configure
# --no-auto-update`: it is never offered an update (Runners::Interface.update_for,
# §14.4).
class RunnerEnvironment < ApplicationRecord
  extend Enumerize
  include RunnerEnvironmentStateMachine

  # Prefixed: origin and state share the value `registered`. The states are
  # RunnerEnvironmentStateMachine's. `registered` is a machine an operator
  # installed `aixle-runner` on (`manual`); `allocated` is one the platform
  # created for a session (runner-coder.md §6).
  enumerize :origin, in: %i[registered allocated], predicates: { prefix: true }

  # §2.5: a machine not heard for this long is offline.
  ONLINE_WINDOW = 90.seconds

  belongs_to :runner
  belongs_to :company
  belongs_to :current_session, class_name: "TerminalSession", optional: true
  # The user who minted the registration token the machine registered with.
  belongs_to :created_by, class_name: "User", optional: true
  has_many :credentials, class_name: "RunnerCredential", inverse_of: :runner_environment

  # The states that can take a session: `registered` (a `manual` machine) and `idle`.
  IN_SERVICE_STATES = %w[registered idle].freeze

  # The platform is still bringing the environment up: it has never been heard
  # and has no container yet (runner-coder.md §15).
  BEING_BUILT_STATES = %w[provisioning booting].freeze

  scope :free, -> { where(state: IN_SERVICE_STATES, current_session_id: nil) }
  # Every environment of a runner that is not `gone`: what `max_environments` counts.
  scope :not_gone, -> { where.not(state: "gone") }
  scope :being_built, -> { where(state: BEING_BUILT_STATES) }
  # The environments the platform made (`origin: allocated`), as against a machine an operator registered.
  scope :platform_made, -> { where(origin: "allocated") }
  # Still being built, and past `Settings.runners.bootstrap_timeout` since the integration handed over a machine.
  scope :build_overdue, ->(now = Time.current) {
    being_built.where(arel_table[:boot_started_at].lteq(now - Settings.runners.bootstrap_timeout.to_f.seconds))
  }
  # Held by no session, or by one that has ended: nothing will advance it any more.
  scope :without_live_holder, -> { where(current_session_id: nil).or(where(current_session_id: TerminalSession.ended.select(:id))) }
  # In service and held by no session: a `coder` environment kept warm after a session, or one that is
  # idle with nothing to take it (runner-coder.md §18.2). A `manual` machine is `registered`, never this.
  scope :idle_unheld, -> { where(state: "idle", current_session_id: nil) }
  scope :holding_session, -> { where.not(current_session_id: nil) }
  # In service and held by a session: the environments whose workspace deadline the platform keeps moving.
  scope :idle_held, -> { where(state: "idle").holding_session }
  # Of a runner that still has an integration; one whose integration was removed has no Coder to ask.
  scope :with_integration, -> { where(runner_id: Runner.where.not(integration_id: nil).select(:id)) }
  # Held by a session whose cleanup will never run (TerminalSession.cleanup_abandoned).
  scope :held_by_abandoned_session, -> { where(current_session_id: TerminalSession.cleanup_abandoned.select(:id)) }
  scope :heard, ->(now = Time.current) { where(last_heartbeat_at: (now - ONLINE_WINDOW)..) }
  # Never heard, or last heard at or before `time`.
  scope :not_heard_since, ->(time) { where(last_heartbeat_at: nil).or(where(arel_table[:last_heartbeat_at].lteq(time))) }

  before_validation { self.company_id ||= runner&.company_id }
  # A session taking or leaving the machine is told to the relay (runner-relay.md §8.1)
  # by the method that changes the hold, after its transaction, not by a callback
  # (runner-layers.md §7.1).

  validates :key, presence: true
  validates :origin, presence: true
  validates :state, presence: true
  # `aixle-runner configure --name`, the hostname by default (§2.2).
  validates :display_name, presence: true, if: :origin_registered?
  validates :display_name, :os, :arch, :runner_version, :protocol_version, :first_seen_ip, length: { maximum: 255 }
  validate :facts_is_an_object
  validate :company_matches_runner, if: -> { runner && company_id }

  # The environment the session holds now, or nil.
  def self.held_by(session)
    find_by(current_session_id: session.id)
  end

  # Holds a session. A `registered` machine that is not busy is free.
  def busy?
    current_session_id.present?
  end

  # Where a person opens the environment's workspace in Coder, or nil: the environment has
  # none yet or no more, or its integration cannot say.
  def workspace_url
    return nil if external_id.blank? || gone?

    runner.integration&.coder_workspace_url(external_id)
  end

  # How the environment is named for people: its display name, else its key.
  def label
    display_name.presence || key
  end

  # The machine left for good by a Revoke on the runner page, not by
  # `aixle-runner unregister`. A machine revoked before the reason was recorded
  # has none and reads as unregistered.
  def revoked_by_operator?
    gone? && state_reason == REVOKED
  end

  # The environment can take a session: `registered` or `idle` (an `idle` one
  # holding a session is busy). `Allocator`, the `free` scope and the
  # availability of a `manual` runner share this one definition.
  def in_service?
    state.to_s.in?(IN_SERVICE_STATES)
  end

  # The platform is still bringing the environment up: `provisioning` or `booting`.
  def being_built?
    state.to_s.in?(BEING_BUILT_STATES)
  end

  # The environment takes no more calls from the platform: it left (`gone`),
  # it failed, or its machine is being deleted (`tearing_down`). A `failed` or
  # `gone` `manual` machine follows with nothing but a Revoke and a new Add machine.
  def out_of_service?
    gone? || failed? || tearing_down?
  end

  # What the machine's last report says keeps it from running sessions (the
  # host runner's preflight, DESIGN.md §6.8: no reachable Docker daemon, too
  # little disk), or nil when the report has no failure.
  def preflight_failure
    facts["preflight_error"].presence if facts.is_a?(Hash)
  end

  def heard?(now = Time.current, within: ONLINE_WINDOW)
    last_heartbeat_at.present? && last_heartbeat_at >= now - within
  end

  # Not heard for `period` or more. A machine never heard counts from its creation.
  def silent_for?(period, now = Time.current)
    (last_heartbeat_at || created_at) <= now - period
  end

  # How the machine shows on the runner page (§2.5): the other states as they
  # are; a `registered` or `idle` one is `offline` unless it is heard, else
  # `online` holding a session and `idle` without one.
  def display_state(now = Time.current)
    return state.to_s unless in_service?
    return "offline" unless heard?(now)

    busy? ? "online" : "idle"
  end

  private

  def facts_is_an_object
    errors.add(:facts, "must be an object") unless facts.is_a?(Hash)
  end

  def company_matches_runner
    errors.add(:company, "must be the runner's company") if company_id != runner.company_id
  end
end

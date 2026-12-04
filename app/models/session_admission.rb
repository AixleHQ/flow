# frozen_string_literal: true

class SessionAdmission < ApplicationRecord
  # Reasons a reservation is deliberately not making progress. None of them is
  # staleness, so the reapers must leave them alone (AD-7, AD-8).
  #
  # `runner_capacity` is a session on an external runner whose every machine is
  # busy (Runners::Reasons::CAPACITY): a wait like `cluster_capacity`,
  # for a machine instead of a pod. `runner_provisioning` is a session whose
  # environment the platform is building for it (Runners::Errors::Pending).
  WAIT_REASONS = [ "concurrency_limit", "namespace_quota", "cluster_capacity", Runners::Reasons::CAPACITY, Runners::Reasons::PROVISIONING ].freeze
  # The reasons the launch itself waits on, which a screen names.
  LAUNCH_WAITS = [ "namespace_quota", "cluster_capacity", Runners::Reasons::CAPACITY, Runners::Reasons::PROVISIONING ].freeze

  belongs_to :terminal_session
  belongs_to :session_admission_pool
  has_many :session_runtime_operations, dependent: :destroy
  scope :unreleased, -> { where(released_at: nil) }
  scope :occupied, -> { unreleased.where.not(admitted_at: nil) }
  # Still in the queue: no worker granted, nobody stopped it.
  scope :queued, -> { unreleased.where(admitted_at: nil, stop_requested_at: nil) }
  scope :of_company, ->(company_id) { joins(terminal_session: :project).where(projects: { company_id: company_id }) }
  # Each admission with its session's type in `session_type`, which
  # SessionAdmissionOrder ranks by, read in the same query.
  scope :with_session_type, -> { joins(:terminal_session).select("session_admissions.*", "terminal_sessions.session_type") }
  scope :waiting, -> { unreleased.where(wait_reason: WAIT_REASONS) }

  # Whether this reservation waits for a machine of its session's runner: every
  # machine is busy, or offline and not yet lapsed (Runners::Core::Allocation).
  def waiting_for_runner_machine?
    wait_reason == Runners::Reasons::CAPACITY
  end

  # Whether no launch has been dispatched for this reservation yet: it is still
  # queued, or granted but not claimed by the relay. Closing it needs no cleanup of
  # a runtime, so it is released at once.
  def unlaunched?
    admitted_at.nil? || (launch_state == "pending" && claimed_at.nil?)
  end

  # The reservation stops waiting for the launch: its container phase goes on. The
  # wait reason goes, and with it the message the wait wrote to `last_error`
  # ("Waiting for a free machine ..."), which would otherwise outlive the wait and
  # show on a session that is already running. A `last_error` that is not a wait's
  # (a refused or failed launch) is left as it is. Assigns only; the caller saves.
  def stop_waiting
    clear_wait_error
    self.wait_reason = nil
  end

  # Whether the reservation waits on something the launch itself waits on (a
  # namespace quota, cluster capacity, a runner's machine), which a screen names.
  def waiting_for_launch?
    wait_reason.in?(LAUNCH_WAITS)
  end

  # Drops the message a launch wait wrote to `last_error`, and only that one: a
  # `last_error` outside a launch wait is left as it is. Assigns only; the caller saves.
  def clear_wait_error
    self.last_error = nil if waiting_for_launch?
  end

  # What this reservation is ACTUALLY waiting on, for the screens that have to
  # tell a person why nothing is happening yet.
  #
  # Neither the session state nor `wait_reason` can answer that alone. A session
  # stays in `queued` from the moment the row is written until the container
  # workflow's first activity calls `start!` — right through dispatch — so the
  # state covers both "nobody has a slot for you" and "your slot is granted, the
  # container is coming up". And `wait_reason` defaults to "concurrency_limit" at
  # insert, so it agrees with whichever reading you already had. Screens took the
  # pair to mean a full pool: an authentication session granted its slot in one
  # second still told the user to wait for capacity.
  def launch_phase
    return "queued_for_slot" if admitted_at.nil?
    return wait_reason if waiting_for_launch?
    return "starting" unless launch_state == "acknowledged"

    "running"
  end
end

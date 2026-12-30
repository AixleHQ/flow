# frozen_string_literal: true

module Notifications
  # Every notification kind, in the order the settings page lists them.
  module Registry
    KIND_CLASSES = [
      Kinds::NeedsAction::StepAwaitingDecision,
      Kinds::Reviews::Requested,
      Kinds::Tasks::Mentioned,
      Kinds::NeedsAction::RunPausedOnLogin,
      Kinds::NeedsAction::AgentLoginExpired,
      Kinds::NeedsAction::ConnectionNeedsReconnect,
      Kinds::NeedsAction::JoinRequested,
      Kinds::Agency::RequestReceived,
      Kinds::Workers::HeldUp,
      Kinds::Runs::FailedMine,
      Kinds::Runs::FailedTriggered,
      Kinds::Runs::FinishedMine,
      Kinds::Runs::FinishedTriggered,
      Kinds::Runs::Cancelled,
      Kinds::Runs::QuotaExceeded,
      Kinds::Runs::HandedOff,
      Kinds::Reviews::Feedback,
      Kinds::Tasks::Assigned,
      Kinds::Tasks::Commented,
      Kinds::Personal::TeamMembershipChanged,
      Kinds::Personal::SessionSuspended,
      Kinds::Personal::RoleChanged,
      Kinds::Personal::InvitationAccepted,
      Kinds::Personal::AppSignedIn,
      Kinds::Agency::AttachmentChanged,
      Kinds::Agency::AttachmentEnded,
      Kinds::Agency::PeopleChanged,
      Kinds::CompanyTemplates::NotMoved,
      Kinds::Product::ReleasePublished
    ].freeze

    class UnknownKind < ArgumentError; end

    module_function

    def all
      @all ||= KIND_CLASSES.map(&:new).freeze
    end

    def by_key
      @by_key ||= all.index_by(&:key).freeze
    end

    def keys = by_key.keys

    def fetch(key)
      by_key.fetch(key.to_s) { raise UnknownKind, "Unknown notification kind #{key.inspect}" }
    end

    def actionable_keys
      all.select(&:actionable?).map(&:key)
    end
  end
end

# frozen_string_literal: true

# What an operator did in /admin: every request but a GET, written by
# Admin::ApplicationController, and every sign-in at /admin/login (OperatorTrail).
# What an operator does in the app while impersonating is not here; the
# impersonation's start and end are in `audits`.
class OperatorAction < ApplicationRecord
  SIGN_IN = "web/admin_sessions#create"
  VERBS = {
    "create" => "Created",
    "update" => "Changed",
    "destroy" => "Deleted",
    "impersonate" => "Impersonated",
    "stop_impersonate" => "Stopped impersonating",
    "provision_totp" => "Set up authentication codes for",
    "sign_out_everywhere" => "Ended every session of",
    "permanent_destroy" => "Permanently deleted",
    "restore" => "Restored"
  }.freeze

  belongs_to :operator, class_name: "User", optional: true

  # Written once, never changed.
  def readonly? = persisted? || super

  def summary
    return operator_id ? "Signed in" : "Sign-in refused" if endpoint == SIGN_IN

    controller, action = endpoint.split("#")
    page = controller.delete_prefix("admin/").humanize(capitalize: false)
    what = subject_label.present? ? "#{subject_type.titleize.downcase} #{subject_label}" : page
    text = "#{VERBS.fetch(action) { action.humanize }} #{what}"
    text += ": #{record_changes.keys.to_sentence}" if record_changes.any? && action != "create" && !action.include?("destroy")
    text
  end
end

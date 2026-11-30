# frozen_string_literal: true

# What an operator did in /admin, written by Admin::ApplicationController: every
# request but a GET, and the GETs of the pages that show customer data
# (`reads_recorded`), file downloads included. Every sign-in at /admin/login too
# (OperatorTrail). What an operator does in the app while impersonating is not
# here; its request log lines name them (`impersonator`).
class OperatorAction < ApplicationRecord
  SIGN_IN = "web/admin_sessions#create"
  VERBS = {
    "index" => "Listed",
    "show" => "Viewed",
    "new" => "Opened a new",
    "edit" => "Opened the form for",
    "create" => "Created",
    "update" => "Changed",
    "destroy" => "Deleted",
    "download" => "Downloaded",
    "impersonate" => "Impersonated",
    "stop_impersonate" => "Stopped impersonating",
    "provision_totp" => "Set up authentication codes for",
    "sign_out_everywhere" => "Ended every session of",
    "permanent_destroy" => "Permanently deleted",
    "restore" => "Restored"
  }.freeze

  belongs_to :operator, class_name: "User", optional: true
  belongs_to :company, optional: true

  # Written once, never changed.
  def readonly? = persisted? || super

  # The filters of the Operator actions page. `operator_id: "none"` is the refused
  # sign-ins, which have no operator; `from`/`to` are whole days.
  def self.filtered(operator_id: nil, company_id: nil, from: nil, to: nil)
    scope = all
    scope = scope.where(operator_id: operator_id == "none" ? nil : operator_id) if operator_id.present?
    scope = scope.where(company_id:) if company_id.present?
    scope = scope.where(created_at: from.beginning_of_day..) if from
    scope = scope.where(created_at: ..to.end_of_day) if to
    scope
  end

  def summary
    return operator_id ? "Signed in" : "Sign-in refused" if endpoint == SIGN_IN

    controller, action = endpoint.split("#")
    page = controller.delete_prefix("admin/").humanize(capitalize: false)
    page = page.singularize if action == "show"
    what = subject_label.present? ? "#{subject_type.titleize.downcase} #{subject_label}" : page
    file = request_params["file"] if action == "download"
    what = "#{file} of #{what}" if file.present? && file != "file"
    text = "#{VERBS.fetch(action) { action.humanize }} #{what}"
    text += ", searching “#{request_params['search']}”" if request_params["search"].present?
    text += ": #{record_changes.keys.to_sentence}" if record_changes.any? && action != "create" && !action.include?("destroy")
    text
  end
end

# frozen_string_literal: true

module Notifications
  # One kind of notification: who receives it, how repeats collapse, and what its Inbox item
  # says. Subclasses declare themselves with `kind` and override the hooks they need.
  class Kind
    include Rails.application.routes.url_helpers

    CATEGORIES = {
      needs_action: "Needs your action",
      runs: "Runs",
      tasks: "Tasks",
      personal: "Personal",
      product: "Product updates"
    }.freeze
    TONES = %i[action danger success info tip neutral].freeze

    class_attribute :key, :category, :label, :description, :default_enabled, :passes_mute, :admins_only,
                    :actionable, :setting, :variant_label, :tone, :icon, instance_writer: false

    # `setting` joins kinds that share one row on the settings page, each a checkbox there
    # labelled `variant`.
    def self.kind(key, category:, label:, description: nil, default: true, passes_mute: false, admins_only: false,
                  actionable: false, setting: nil, variant: nil, tone: :neutral, icon: :bell)
      raise ArgumentError, "unknown category #{category}" unless CATEGORIES.key?(category)
      raise ArgumentError, "unknown tone #{tone}" unless TONES.include?(tone)

      self.key = key
      self.category = category
      self.label = label
      self.description = description
      self.default_enabled = default
      self.passes_mute = passes_mute
      self.admins_only = admins_only
      self.actionable = actionable
      self.setting = setting || key
      self.variant_label = variant
      self.tone = tone
      self.icon = icon
    end

    def actionable? = actionable
    # Belongs to no company, so it is shown in every company's Inbox and no workspace mute applies.
    def companyless? = category == :product
    # Whether an app may mark the item read or archive it through the client API.
    def app_may_change? = true
    def passes_mute? = passes_mute
    def admins_only? = admins_only

    # --- Fan-out ---------------------------------------------------------------------------

    # @return [Array<Integer>] the people this event is for, before access, settings and mutes
    def recipient_ids(_event) = []

    # Checked when the job runs: an event handled before its job ran sends nothing.
    def relevant?(_event) = true

    def group_key(_event) = nil

    # The snapshot the item renders from once its subject is gone: names and numbers only.
    def params(_event) = {}

    # --- Rendering ---------------------------------------------------------------------------

    def title(_notification) = []
    def meta(_notification) = []
    def quote(notification) = quotes([ notification ])[notification.id]

    # Keyed by notification id. A page asks for every quote at once (Inbox.preload_quotes),
    # so a kind that quotes a record reads them in one query, not one per item.
    def quotes(_notifications) = {}

    def action_label(_notification) = nil
    def target_path(_notification) = nil

    # A list under the title: `{ area:, text: }` pairs.
    def highlights(_notification) = []

    private

    def text(*parts)
      parts.compact.map { |part| part.is_a?(Hash) ? part : { text: part.to_s, strong: false } }
    end

    def strong(value)
      { text: value.to_s, strong: true }
    end

    def param(notification, name)
      notification.params[name.to_s]
    end

    def excerpts(notifications, model, id_param, column)
      texts = model.where(id: notifications.filter_map { |n| param(n, id_param) }).pluck(:id, column).to_h
      notifications.to_h { |n| [ n.id, texts[param(n, id_param)].to_s.squish.truncate(200).presence ] }
    end

    def company_slug(notification)
      notification.company.slug
    end

    def run_path(notification, run_id = param(notification, :run_id))
      return nil unless notification.project_id && run_id

      company_project_workflow_run_path(notification.project_id, run_id, company_slug: company_slug(notification))
    end

    def task_path(notification, anchor: nil)
      number = param(notification, :task_number)
      return nil unless notification.project_id && number

      company_project_task_path(notification.project_id, number, company_slug: company_slug(notification), anchor: anchor)
    end

    def project_name(notification)
      param(notification, :project_name) || (notification.project&.name if notification.project_id)
    end

    def run_label(notification, run_id = param(notification, :run_id))
      "Run ##{run_id}"
    end

    def run_params(run)
      { run_id: run.id, workflow_name: run.workflow&.name, project_name: run.project&.name }
    end

    def task_params(task)
      { task_number: task.number, task_title: task.title, project_name: task.board&.project&.name }
    end

    def task_label(notification)
      "##{param(notification, :task_number)} #{param(notification, :task_title)}"
    end

    def actor_name(notification)
      param(notification, :actor_name) || notification.actor&.name || "Someone"
    end
  end
end

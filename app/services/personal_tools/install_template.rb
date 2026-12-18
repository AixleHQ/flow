# frozen_string_literal: true

module PersonalTools
  # The install page's path, over MCP. Into an existing project a same-named
  # resource with different content is a conflict the caller must resolve, and
  # in a project that has boards every template board needs a choice, before
  # anything is written.
  class InstallTemplate < Base
    tool do
      display_name "Install Template"
      description "Install a catalog template. Give company_id (and optionally project_name) to create a new " \
                  "project, or project_id to add it to an existing one. Call with dry_run first: it returns " \
                  "the plan, including conflicts with same-named resources, which you resolve through " \
                  "`resolutions` (\"agents.<key>\": \"use_existing\" | \"copy\"). Into a project that has " \
                  "boards, each template board needs `boards` (a board of its own, or merged into a project " \
                  "board), and a template column that reuses a project column running another workflow needs " \
                  "`workflow_choice`; ask the user, and the tool lists what is still open. " \
                  "Every trigger is installed inactive; the result names the checklist page where the user " \
                  "activates them and adds what is still missing. Third-party containers and prompt text " \
                  "come with the template — confirm with the user before installing."
      audience :user
      tags :templates
      param :template, type: :string, description: "Template identifier, namespace/slug.", required: true
      param :version, type: :integer, description: "Version read with get_template; refused if it changed."
      param :commit_sha, type: :string, description: "commit_sha read with get_template; refused if it changed."
      param :company_id, type: :integer, description: "Company to create a new project in."
      param :project_id, type: :integer, description: "Existing project to install into (not for project templates)."
      param :project_name, type: :string, description: "Name for the new project. Defaults to the template name."
      param :inputs, type: :object, description: "Answers to the template's inputs, keyed by input key."
      param :secrets, type: :object,
                      description: "Secret values to store now, keyed by secret name. Write-only: never returned. " \
                                   "Leave out to have the user add them on the checklist page."
      param :resolutions, type: :object, description: "Conflict decisions from the dry run's plan."
      param :boards, type: :object,
                     description: "For a project that has boards: per template board key (the plan's `boards`), " \
                                  "{\"action\": \"new\", \"name\"?, \"key\"?} for a board of its own (name " \
                                  "and key default to the template's), or {\"action\": \"merge\", " \
                                  "\"target_board\": \"<project board key>\"} to append its new columns to that board."
      param :workflow_choice, type: :object,
                              description: "Per column key of the plan's `workflow_conflicts`: \"project\" keeps the " \
                                           "column's workflow (the template's installs on no column), " \
                                           "\"template\" makes the column run the template's."
      param :idempotency_key, type: :string,
                              description: "Any unique string for this install; repeating a call with the same key " \
                                           "returns the first install instead of creating another.",
                              required: true
      param :dry_run, type: :boolean, description: "Return the plan without installing."
    end

    def execute
      template = CatalogTemplate.find_for(params[:template], user)
      return error("Template '#{params[:template]}' is not in the catalog") unless template

      installer = Templates::Installer.new(
        catalog_template: template, user: user, target: target, idempotency_key: params[:idempotency_key],
        inputs: hash_param(:inputs), secrets: hash_param(:secrets), resolutions: hash_param(:resolutions),
        boards: hash_param(:boards), workflow_choice: hash_param(:workflow_choice),
        expected: { version: params[:version], commit_sha: params[:commit_sha] }.compact, actor: version_actor
      )
      plan = installer.plan
      return success(installed: false, plan: Templates::Presenter.plan(plan)) if params[:dry_run]
      return error(open_choices(plan)) if plan.choices_open?
      return success(installed: false, plan: Templates::Presenter.plan(plan)) unless plan.resolved?

      result = installer.apply
      success(installed: true, created: result.created, project_id: result.project.id,
              project_name: result.project.name, template_install_id: result.install.id,
              checklist: result.install.setup_items.map { |item| Templates::Presenter.setup_item(item) },
              checklist_url: checklist_url(result))
    rescue Templates::Planner::Error => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Install failed: #{e.record.errors.full_messages.to_sentence}")
    end

    private

    def target
      if params[:project_id].present?
        { project: find_project! }
      else
        { company: resolve_company!, project_name: params[:project_name] }
      end
    end

    def open_choices(plan)
      "Not installed: this project has boards, so the template needs these choices. Call install_template " \
        "again with `boards` ({\"<template board key>\": {\"action\": \"new\" | \"merge\", ...}}) and " \
        "`workflow_choice` ({\"<column key>\": \"project\" | \"template\"}):\n" +
        Templates::BoardPlanner.open_choices(plan).map { |line| "- #{line}" }.join("\n")
    end

    def hash_param(key)
      value = params[key]
      value.is_a?(Hash) ? value.to_h.transform_values { |v| v.is_a?(Hash) ? v : v.to_s } : {}
    end

    def checklist_url(result)
      Rails.application.routes.url_helpers.company_project_template_install_url(
        result.project, result.install,
        company_slug: result.project.company.slug, host: Settings.domain, protocol: Settings.protocol
      )
    end
  end
end

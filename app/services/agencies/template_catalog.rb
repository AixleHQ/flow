# frozen_string_literal: true

module Agencies
  # An agency's own template catalog (docs/design/agency-partners.md §6.5): what the
  # agency built, published (Templates::Publisher) as a template only its staff see,
  # then installed in many clients at once. Rows live in catalog_templates beside the
  # public catalog's, under a namespace the public catalog cannot use.
  module TemplateCatalog
    Outcome = Struct.new(:company, :ok, :message, :project_id, keyword_init: true)

    module_function

    def templates(agency)
      CatalogTemplate.where(agency_id: agency.id, revoked_at: nil).order(:name)
    end

    def withdraw!(agency:, template_id:)
      templates(agency).find(template_id).update!(revoked_at: Time.current, revocation_reason: "Withdrawn by the agency")
    end

    # One new project per client, installed as `user` through the client's own
    # rules: a client where the person may not create projects is refused there.
    # A client that has an earlier version is brought up to this one instead.
    def install!(agency:, user:, template_id:, company_ids:)
      template = templates(agency).find(template_id)
      Company.where(id: Array(company_ids)).where(id: agency.clients.select(:id)).order(:name).map do |company|
        install = latest_install(template, company)
        if install.nil? then install_one(template, user, company)
        elsif install.version < template.version then update_one(template, user, company, install.project)
        else Outcome.new(company: company, ok: false, message: "already has version #{install.version}")
        end
      end
    end

    def install_one(template, user, company)
      installer = Templates::Installer.new(catalog_template: template, user: user,
                                           target: { company: company, project_name: template.name },
                                           idempotency_key: SecureRandom.uuid)
      result = installer.apply
      Outcome.new(company: company, ok: true, message: "installed", project_id: result.project.id)
    rescue Templates::Planner::Error, ActiveRecord::RecordInvalid => e
      Outcome.new(company: company, ok: false, message: e.message)
    end

    def latest_install(template, company)
      TemplateInstall.joins(:project).merge(Project.with_state(:active))
                     .where(namespace: template.namespace, slug: template.slug, projects: { company_id: company.id })
                     .order(version: :desc, created_at: :desc).first
    end

    # The project the client installed the template into takes its current
    # version: rows and workflows of the same name take the new content, what the
    # template added is created, triggers stay as the client left them.
    def update_one(template, user, company, project)
      installer = Templates::Installer.new(catalog_template: template, user: user, target: { project: project },
                                           idempotency_key: SecureRandom.uuid, replace: true)
      installer.apply
      Outcome.new(company: company, ok: true, message: "updated", project_id: project.id)
    rescue Templates::Planner::Error, ActiveRecord::RecordInvalid, WorkflowAggregateSave::Invalid => e
      Outcome.new(company: company, ok: false, message: e.message)
    end

    # Which version each client runs, from the installs made of each template.
    def installed_versions(template, company_ids)
      TemplateInstall.joins(:project).where(namespace: template.namespace, slug: template.slug,
                                            projects: { company_id: company_ids })
                     .group("projects.company_id").maximum(:version)
    end
  end
end

# frozen_string_literal: true

module Notifications
  # A person's notification settings: one switch per kind, stored only where it differs from
  # the kind's default, so a default changed later still reaches everyone who never touched it.
  module Preferences
    module_function

    def payload(user)
      admin = user.company_memberships.active.where(role: "admin").exists?
      overrides = user_overrides(user)
      kinds = Registry.all.reject { |kind| kind.admins_only? && !admin }
      {
        categories: Kind::CATEGORIES.filter_map do |category, label|
          rows = kinds.select { |kind| kind.category == category }.group_by(&:setting).values
          next if rows.empty?

          { key: category.to_s, label: label, rows: rows.map { |variants| row(variants, overrides) } }
        end,
        muted_projects: muted_projects(user),
        mutable_projects: mutable_projects(user),
        muted_companies: muted_companies(user),
        mutable_companies: mutable_companies(user),
        digest: user.inbox_digest,
        customized: overrides.any?
      }
    end

    # `changes` maps kind keys to true/false. An unknown key raises Registry::UnknownKind.
    def update(user, changes)
      changes.each do |key, enabled|
        kind = Registry.fetch(key)
        enabled = ActiveModel::Type::Boolean.new.cast(enabled)
        if enabled == kind.default_enabled
          NotificationPreference.where(user_id: user.id, kind: kind.key).delete_all
        else
          NotificationPreference.upsert({ user_id: user.id, kind: kind.key, enabled: enabled },
                                        unique_by: %i[user_id kind])
        end
      end
    end

    def reset(user)
      NotificationPreference.where(user_id: user.id).delete_all
    end

    def mute(user, project)
      NotificationProjectMute.find_or_create_by!(user: user, project: project)
    rescue ActiveRecord::RecordNotUnique
      NotificationProjectMute.find_by!(user: user, project: project)
    end

    def unmute(user, project_id)
      NotificationProjectMute.where(user_id: user.id, project_id: project_id).delete_all
    end

    def user_overrides(user)
      NotificationPreference.where(user_id: user.id).pluck(:kind, :enabled).to_h
    end

    def row(variants, overrides)
      first = variants.first
      {
        key: first.setting,
        label: first.label,
        description: first.description,
        passes_mute: first.passes_mute?,
        admins_only: first.admins_only?,
        tone: first.tone.to_s,
        variants: variants.map do |kind|
          { key: kind.key, label: kind.variant_label, default: kind.default_enabled,
            enabled: overrides.fetch(kind.key, kind.default_enabled) }
        end
      }
    end

    def muted_companies(user)
      muted = NotificationCompanyMute.where(user_id: user.id).pluck(:company_id)
      companies_of(user).select { |company| muted.include?(company.id) }.map { |company| company_option(company) }
    end

    def mutable_companies(user)
      muted = NotificationCompanyMute.where(user_id: user.id).pluck(:company_id)
      companies_of(user).reject { |company| muted.include?(company.id) }.map { |company| company_option(company) }
    end

    def companies_of(user)
      Company.where(id: user.company_memberships.active.select(:company_id)).order(:name).to_a
    end

    def company_option(company) = { id: company.id, name: company.name }

    def muted_projects(user)
      NotificationProjectMute.where(user_id: user.id, project_id: Project.for_user(user).select(:id))
                             .includes(project: :company).order(:created_at)
                             .map { |mute| project_option(mute.project) }
    end

    def mutable_projects(user)
      muted_ids = NotificationProjectMute.where(user_id: user.id).select(:project_id)
      Project.for_user(user).where.not(id: muted_ids).includes(:company).order(:name).limit(500)
             .map { |project| project_option(project) }
    end

    def project_option(project)
      { id: project.id, name: project.name, company_name: project.company.name }
    end
  end
end

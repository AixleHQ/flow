# frozen_string_literal: true

# The public template catalog (design D16): readable without signing in.
# Installing goes through Web::Company::TemplateInstallsController, in the
# company the person was last on; a guest signs in first and is brought back to
# the version they saw.
class Web::TemplatesController < Web::ApplicationController
  layout "inertia"

  skip_before_action :enforce_onboarding
  skip_before_action :redirect_super_admin_to_admin_panel
  before_action :allow_search_indexing, only: %i[index show]

  def index
    templates = CatalogTemplate.listed.order(install_count: :desc, name: :asc)
    publishers = CatalogNamespace.all.index_by(&:name)
    render inertia: "Templates/IndexPage", props: {
      templates: templates.map { |template| Templates::Presenter.summary(template, publishers: publishers) },
      signed_in: signed_in?
    }
  end

  def show
    template = CatalogTemplate.visible_to(current_user).find_by!(namespace: params[:namespace], slug: params[:slug])
    render inertia: "Templates/ShowPage", props: {
      template: Templates::Presenter.detail(template),
      install_path: template.revoked? ? nil : install_template_path(template.namespace, template.slug, version: template.version),
      signed_in: signed_in?,
      company_actions: template.company ? company_actions(template) : nil
    }
  end

  def install
    install = { namespace: params[:namespace], slug: params[:slug], version: params[:version].to_i }
    if signed_in? && (company = template_company(install))
      return redirect_to(new_company_template_install_path(**install, company_slug: company.slug))
    end
    return redirect_to(new_company_template_install_path(**install)) if signed_in? && current_company

    remember_pending_template_install(**install)
    redirect_to login_path
  end

  private

  # A company's template installs only into that company, whichever one the person was last on.
  def template_company(install)
    CatalogTemplate.visible_to(current_user).where.not(company_id: nil)
                   .find_by(namespace: install[:namespace], slug: install[:slug])&.company
  end

  def company_actions(template)
    source = template.source_project
    {
      template_id: template.id,
      catalog_path: company_templates_path(company_slug: template.company.slug),
      withdraw_path: template.withdrawable_by?(current_user) ? company_template_path(template, company_slug: template.company.slug) : nil,
      new_version_path: source ? company_project_aixle_builder_start_path(source, company_slug: template.company.slug) : nil,
      new_version_blocked: new_version_blocked(template, source)
    }
  end

  def new_version_blocked(template, source)
    return "This template was withdrawn" if template.revoked?
    return "The project it was published from was deleted" unless source
    return "#{source.name} is archived" unless source.state.to_s == "active"
    return "You cannot change #{source.name}" unless source.accessible_by?(current_user)

    ids = Array(template.source_selection["workflow_ids"])
    return nil if ids.empty? || source.workflows.active.not_drafts.where(id: ids).count == ids.size

    "A workflow of this template was archived or deleted"
  end
end

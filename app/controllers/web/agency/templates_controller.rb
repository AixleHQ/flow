# frozen_string_literal: true

# The agency's own template catalog (docs/design/agency-partners.md §6.5): publish a
# project as a template, then install it in many clients at once.
class Web::Agency::TemplatesController < Web::Agency::ApplicationController
  before_action :require_agency_admin, only: %i[create destroy install]

  def index
    clients = client_companies.to_a
    render inertia: "Agency/Templates/Index", props: {
      templates: Agencies::TemplateCatalog.templates(@agency).map { |template| template_row(template, clients) },
      clients: clients.map { |company| { id: company.id, name: company.name } },
      projects: publishable_projects.map { |project| { id: project.id, name: project.name, company_name: project.company.name } }
    }
  end

  def create
    name = params[:name].to_s.strip
    return publish_failed(name: "Enter a name") if name.empty?

    project = publishable_projects.find(params.require(:project_id))
    template = Agencies::TemplateCatalog.publish!(agency: @agency, project: project, name: name, summary: params[:summary])
    redirect_to agency_templates_path(agency_slug: @agency.slug),
                notice: "#{template.name} version #{template.version} is in the catalog"
  rescue Templates::Exporter::ExportError => e
    publish_failed(project_id: e.errors.to_sentence)
  rescue ActiveRecord::RecordInvalid => e
    publish_failed(name: e.record.errors.full_messages.to_sentence)
  end

  def destroy
    Agencies::TemplateCatalog.withdraw!(agency: @agency, template_id: params[:id])
    redirect_to agency_templates_path(agency_slug: @agency.slug), notice: "Withdrawn from the catalog"
  end

  def install
    outcomes = Agencies::TemplateCatalog.install!(agency: @agency, user: current_user, template_id: params.require(:template_id),
                                                  company_ids: params[:company_ids])
    done, failed = outcomes.partition(&:ok)
    installed, updated = done.partition { |outcome| outcome.message == "installed" }
    flash = {}
    notice = []
    notice << "Installed in #{installed.map { |o| o.company.name }.to_sentence}" if installed.any?
    notice << "Updated in #{updated.map { |o| o.company.name }.to_sentence}" if updated.any?
    flash[:notice] = notice.join(". ") if notice.any?
    if failed.any?
      flash[:alert] = failed.first(5).map { |o| "#{o.company.name}: #{o.message}" }.join("; ")
    end
    redirect_to agency_templates_path(agency_slug: @agency.slug), **flash
  end

  private

  def publish_failed(errors)
    redirect_to agency_templates_path(agency_slug: @agency.slug), inertia: { errors: errors }
  end

  # Projects the person may export: those they reach in the agency's clients and
  # in the agency's own workspaces.
  def publishable_projects
    company_ids = @agency.clients.select(:id).map(&:id) + @agency.own_workspaces.pluck(:company_id)
    Project.for_user(current_user).where(company_id: company_ids).with_state(:active).includes(:company).order(:name)
  end

  def template_row(template, clients)
    versions = Agencies::TemplateCatalog.installed_versions(template, clients.map(&:id))
    { id: template.id, name: template.name, summary: template.summary, version: template.version,
      updated_at: template.updated_at.utc.iso8601,
      installed: clients.filter_map do |company|
        version = versions[company.id]
        { company_id: company.id, version: version } if version
      end }
  end
end

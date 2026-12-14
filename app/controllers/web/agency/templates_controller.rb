# frozen_string_literal: true

# The agency's own template catalog (docs/design/agency-partners.md §6.5): templates an
# agency admin published over the MCP (publish_template), installed in many clients at once.
class Web::Agency::TemplatesController < Web::Agency::ApplicationController
  before_action :require_agency_admin, only: %i[destroy install]

  def index
    clients = client_companies.to_a
    render inertia: "Agency/Templates/Index", props: {
      templates: Agencies::TemplateCatalog.templates(@agency).map { |template| template_row(template, clients) },
      clients: clients.map { |company| { id: company.id, name: company.name } }
    }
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

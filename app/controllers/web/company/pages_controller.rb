# frozen_string_literal: true

class Web::Company::PagesController < Web::Company::ApplicationController
  def index
    pages = Page.shared_with(current_company).includes(:project).order(updated_at: :desc).to_a
    project_names = Project.names_for(pages.map(&:project).uniq, current_user)
    render inertia: "Company/Pages/Index", props: {
      pages: pages.map { |page| CompanySharedPageResource.new(page, params: { project_names: project_names }).to_h }
    }
  end

  # A new tab lands here and goes on to a freshly signed canvas address: one baked into the
  # list would expire while the list stays open.
  def open
    page = Page.shared_with(current_company).find(params[:id])
    reason = Pages::CompanySharing.unavailable_reason(page)
    return redirect_to(company_pages_path, alert: "#{page.title}: #{reason}") if reason

    redirect_to Pages::CompanySharing.open_url(page), allow_other_host: true
  end
end

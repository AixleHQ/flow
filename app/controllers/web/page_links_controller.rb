# frozen_string_literal: true

# A page's address in Flow by its public id (docs/design/interactive-pages.md §6.3): where
# the pages domain sends a visitor of a page that takes no password. The address is shown
# to anyone, so it names neither the company nor the project.
class Web::PageLinksController < Web::ApplicationController
  def show
    unless signed_in?
      remember_pending_page(params[:public_id])
      return redirect_to(login_path)
    end

    page = Page.find_by(public_id: params[:public_id].to_s.downcase)
    path = page && path_for(page)
    path ? redirect_to(path) : render_not_found
  end

  private

  def path_for(page)
    slug = page.project.company.slug
    return company_project_page_path(page.project_id, page, company_slug: slug) if Project.for_user(current_user).exists?(page.project_id)

    open_company_page_path(page, company_slug: slug) if reads_as_company_member?(page)
  end

  def reads_as_company_member?(page)
    membership = current_user.active_memberships.find { |m| m.company_id == page.project.company_id }
    membership.present? && !membership.delegated? && Page.shared_with(page.project.company).exists?(page.id)
  end
end

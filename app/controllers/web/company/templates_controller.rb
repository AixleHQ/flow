# frozen_string_literal: true

# A company's own template catalog (docs/design/company-templates.md §6). A template is
# made over the MCP (publish_template); here people find, install and withdraw them.
class Web::Company::TemplatesController < Web::Company::ApplicationController
  def index
    templates = CatalogTemplate.of_company(current_company).where(revoked_at: nil).includes(:published_by, :company)
                               .order(updated_at: :desc)
    render inertia: "Templates/CompanyIndexPage", props: {
      templates: -> { templates.map { |template| Templates::Presenter.summary(template) } }
    }
  end

  def destroy
    template = CatalogTemplate.of_company(current_company).where(revoked_at: nil).find(params[:id])
    unless template.withdrawable_by?(current_user)
      return redirect_to template_path(template.namespace, template.slug),
                         alert: "Only its publisher, the owner of its project or an admin can withdraw this template"
    end

    template.update!(revoked_at: Time.current, revocation_reason: "Withdrawn by #{current_user.name}")
    redirect_to company_templates_path, notice: "#{template.name} was withdrawn. Earlier installs keep working."
  end
end

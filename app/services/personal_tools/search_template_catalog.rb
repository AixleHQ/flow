# frozen_string_literal: true

module PersonalTools
  # The template catalog, as its public page browses it.
  class SearchTemplateCatalog < Base
    tool do
      display_name "Search Template Catalog"
      description "Search the templates you can install: the public Community catalog, reviewed by the Flow " \
                  "maintainers, and the templates of the companies you work in, published by their people. " \
                  "Omit the query to list everything. Read one with get_template, then install_template; a " \
                  "company's template installs only into that company."
      audience :user
      tags :templates
      read_only
      param :query, type: :string, description: "Words to match in the name or summary."
      param :kind, type: :string, enum: Templates::Package::KINDS, description: "Only templates of this kind."
      param :namespace, type: :string, description: "Only templates of this publisher (namespace)."
      param :source, type: :string, enum: %w[community company],
                     description: "community: the public catalog; company: your companies' own. Default both."
    end

    LIMIT = 50

    def execute
      scope = CatalogTemplate.visible_to(user).where(agency_id: nil, revoked_at: nil).order(install_count: :desc, name: :asc)
      scope = scope.where(company_id: nil) if params[:source] == "community"
      scope = scope.where.not(company_id: nil) if params[:source] == "company"
      scope = scope.where(kind: params[:kind]) if params[:kind].present?
      scope = scope.where(namespace: params[:namespace]) if params[:namespace].present?
      if params[:query].present?
        pattern = "%#{CatalogTemplate.sanitize_sql_like(params[:query].to_s.strip)}%"
        scope = scope.where("name ILIKE :q OR summary ILIKE :q", q: pattern)
      end
      publishers = CatalogNamespace.all.index_by(&:name)
      success(results: scope.limit(LIMIT).map { |template| Templates::Presenter.summary(template, publishers: publishers) })
    end
  end
end

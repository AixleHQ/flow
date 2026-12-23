# frozen_string_literal: true

module InternalTools
  # Publishes a page this session can edit as its next version
  # (docs/design/interactive-pages.md §6.5).
  class PagePublish < Base
    include Concerns::PageScope

    SHARING_REFUSAL = "A page's own agent cannot change who sees the page: a member does, in the page's settings. " \
                      "Publish again without shared_with_company."

    tool do
      display_name "Publish Page"
      description "Publish the content of a page you can edit as its next version: by default the folder " \
                  "/workspace/pages/<id>/content/, or another folder inside /workspace. Every version is kept; " \
                  "visitors see the latest; the same files as the latest version make no new one. The folder " \
                  "needs an index.html and must load nothing from the network. Flow shows the files under " \
                  "documents/ (.docx, .pdf, .xlsx, .csv, images) beside the page, as their readers get them."
      tags :pages
      inject_when :page_editor
      user_attachable false
      param :page_id, type: :string, required: true, description: PAGE_ID_PARAM
      param :folder, type: :string, description: "The folder to publish; defaults to the page's content folder."
      param :shared_with_company, type: :boolean,
                                  description: "Show the page to every member of the company, who read it signed in " \
                                               "to Flow, without the password, or stop with false. Leave it out to " \
                                               "keep the page as it is; pass it only when your instructions ask for " \
                                               "it. A page's own agent cannot change it."
    end

    def execute
      page = editable_page
      return error(page_unavailable) unless page

      share = ActiveModel::Type::Boolean.new.cast(params[:shared_with_company])
      # Visitors steer a page agent, so it must not widen who reads the page.
      return error(SHARING_REFUSAL) if !share.nil? && session.page_agent?

      folder = params[:folder].presence || Pages::Workspace.content_dir(page)
      version = Pages::Bundle.ingest!(page: page, tarball: snapshot(folder), source: "publish", session: session)
      if !share.nil? && share != page.shared_with_company?
        return error(page.errors.full_messages.to_sentence) unless Pages::PageSettings.update(page, shared_with_company: share)
      end
      extra = version.previously_new_record? ? {} : { unchanged: true }
      documents = Pages::Documents.paths(version)
      extra[:documents] = documents if documents.any?
      success(page_json(page.reload, version: version.number,
                        shared_with_company: page.shared_with_company?, **extra))
    rescue Pages::Snapshot::Failed, Pages::Bundle::Invalid => e
      error(e.message)
    end
  end
end

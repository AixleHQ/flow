# frozen_string_literal: true

module InternalTools
  # Publishes a page this session can edit as its next version
  # (docs/design/interactive-pages.md §6.5).
  class PagePublish < Base
    include Concerns::PageScope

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
    end

    def execute
      page = editable_page
      return error(page_unavailable) unless page

      folder = params[:folder].presence || Pages::Workspace.content_dir(page)
      version = Pages::Bundle.ingest!(page: page, tarball: snapshot(folder), source: "publish", session: session)
      extra = version.previously_new_record? ? {} : { unchanged: true }
      documents = Pages::Documents.paths(version)
      extra[:documents] = documents if documents.any?
      success(page_json(page.reload, version: version.number, **extra))
    rescue Pages::Snapshot::Failed, Pages::Bundle::Invalid => e
      error(e.message)
    end
  end
end

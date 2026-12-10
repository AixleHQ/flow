# frozen_string_literal: true

module PersonalTools
  # A new canvas for a page, from a member's own agent (docs/design/interactive-pages.md
  # §6.4). Every version is kept; visitors see the latest.
  class PublishPageVersion < Base
    include PageSupport

    tool do
      display_name "Publish Page Version"
      description "Publish a new version of a page's canvas: `html` (one self-contained HTML file) or " \
                  "`upload_id` (a folder, see create_page_upload). Every version is kept and visitors see the " \
                  "latest; the same files as the latest version make no new one. A page agent already running " \
                  "reads the new version when its session next starts."
      audience :user
      tags :reviews
      returns page: "ToolOutputs::PageResource", version: :integer, unchanged: optional(:boolean)
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
      param :page_id, type: :integer, required: true, description: PAGE_ID_PARAM
      param :html, type: :string, description: HTML_PARAM
      param :upload_id, type: :string, description: UPLOAD_ID_PARAM
    end

    def execute
      project = find_project!
      authorize_pages!(project, :update?)
      page = find_page!(project)
      return error("This page was taken down") if page.taken_down_at

      tarball = canvas_tarball(project)
      return error("Pass html or upload_id") unless tarball

      version = Pages::Bundle.ingest!(page: page, tarball: tarball, source: "manual", session: session)
      discard_upload
      extra = version.previously_new_record? ? {} : { unchanged: true }
      success(page: ToolOutputs::PageResource.new(page.reload).to_h, version: version.number, **extra)
    rescue Refused, Pages::Bundle::Invalid => e
      error(e.message)
    end
  end
end

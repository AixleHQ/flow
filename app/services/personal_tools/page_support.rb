# frozen_string_literal: true

module PersonalTools
  # Shared by the page tools (docs/design/interactive-pages.md §6.6): the page a call
  # names, the step its agent takes its setup from, the canvas a call brings, and the
  # page as the tools return it.
  module PageSupport
    POLICY = Web::Company::Projects::PagesPolicy
    PAGE_ID_PARAM = "The page (see list_pages)."
    HTML_PARAM = "The canvas as one self-contained HTML file, published as index.html: everything inline, " \
                 "nothing loaded from the network. For a canvas of several files use upload_id."
    UPLOAD_ID_PARAM = "From create_page_upload, once the gzipped tar of the folder is uploaded."
    SETUP_STEP_PARAM = "A workflow step of this project (see get_workflow) whose agent, instructions, tools and " \
                       "skills the page agent takes, read at every start; the step itself does not run. Without " \
                       "one the page agent has only the brief and the page."

    class Refused < StandardError; end

    private

    def authorize_pages!(project, query)
      authorize!(project, query, policy: POLICY, project: project)
      refusal = Pages::Availability.refusal(project)
      raise Refused, refusal if refusal
    end

    def find_page!(project)
      page = Page.where(project: project).find_by(id: params[:page_id])
      raise Base::NotFoundError, "Page #{params[:page_id]} not found in project #{project.id}" unless page

      page
    end

    def find_setup_step!(project)
      return nil if params[:setup_step_id].blank?

      step = Pages::PageSettings.steps(project).find_by(id: params[:setup_step_id])
      raise Base::NotFoundError, "Step #{params[:setup_step_id]} is not a step of a live workflow of project #{project.id}" unless step

      step
    end

    # The gzipped tar to publish, from `html` or from an upload, or nil when the call brings neither.
    def canvas_tarball(project)
      raise Refused, "Pass either html or upload_id, not both" if !params[:html].nil? && params[:upload_id].present?
      return Pages::Bundle.from_files("index.html" => params[:html].to_s) unless params[:html].nil?
      return nil if params[:upload_id].blank?

      uploaded_tarball(project)
    end

    def uploaded_tarball(project)
      claim = CreatePageUpload.redeem(params[:upload_id])
      raise Refused, "upload_id is invalid or has expired; start again with create_page_upload" unless claim
      unless claim["project_id"] == project.id && claim["user_id"] == user.id
        raise Refused, "upload_id was issued for another project or user"
      end

      @upload = Uploads::CacheUpload.new(claim["cache_id"])
      @upload.read(limit: PageVersion::MAX_BYTES)
    rescue Uploads::CacheUpload::Missing
      raise Refused, "Nothing has been uploaded for this upload_id yet; PUT the file to its upload_url first"
    rescue Uploads::CacheUpload::TooLarge
      raise Refused, "The upload is larger than #{PageVersion::MAX_BYTES / 1.megabyte} MiB"
    end

    def discard_upload
      @upload&.delete
    end
  end
end

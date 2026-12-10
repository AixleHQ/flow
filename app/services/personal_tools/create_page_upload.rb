# frozen_string_literal: true

module PersonalTools
  # The first half of publishing a folder as a page's canvas. A model cannot carry a
  # site's bytes in tool arguments, so the caller PUTs a gzipped tar of the folder
  # straight to storage and hands the upload_id this returns to create_page or
  # publish_page_version. The upload_id is signed and names the project and the user.
  class CreatePageUpload < Base
    include PageSupport

    EXPIRES_IN = 1.hour
    PURPOSE = :page_upload

    tool do
      display_name "Create Page Upload"
      description "Start publishing a folder as a page's canvas: index.html at its top and everything it " \
                  "loads, nothing from the network, at most 20 MiB and 500 files. Pack the folder as a " \
                  "gzipped tar (`tar -czf page.tgz -C <folder> .`), PUT it to the upload_url this returns, " \
                  "valid for one hour (`curl -sS -X PUT -T page.tgz '<upload_url>'`), then pass the upload_id " \
                  "to create_page or publish_page_version. One HTML file needs no upload: pass it as `html`."
      audience :user
      tags :reviews
      returns upload_id: :string, upload_url: :string, method: enum("PUT"), expires_in_seconds: :integer
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
    end

    def self.issue(upload:, project:, user:)
      verifier.generate({ "cache_id" => upload.id, "project_id" => project.id, "user_id" => user.id },
                        expires_in: EXPIRES_IN, purpose: PURPOSE)
    end

    # Nil when the id was not issued here, has been altered, or has expired.
    def self.redeem(upload_id)
      verifier.verified(upload_id.to_s, purpose: PURPOSE)
    end

    def self.verifier = Rails.application.message_verifier(PURPOSE)

    def execute
      project = find_project!
      authorize_pages!(project, :create?)

      upload = Uploads::CacheUpload.mint(filename: "page.tgz")
      success(upload_id: self.class.issue(upload: upload, project: project, user: user),
              upload_url: CacheUploadUrl.call(upload, expires_in: EXPIRES_IN), method: "PUT",
              expires_in_seconds: EXPIRES_IN.to_i)
    rescue Refused => e
      error(e.message)
    end
  end
end

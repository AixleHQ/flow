# frozen_string_literal: true

module PersonalTools
  # The first half of putting a binary file into a custom tool: the caller PUTs
  # the bytes straight to storage and passes the upload_id this returns in
  # create_custom_tool's or update_custom_tool's `files`. The upload_id is
  # signed and names the project, the user and the path, so it cannot be spent
  # elsewhere.
  class CreateToolFileUpload < Base
    EXPIRES_IN = 1.hour
    PURPOSE = :tool_file_upload

    tool do
      display_name "Create Tool File Upload"
      description "Start adding a binary file (a compiled program, an archive; up to 50 MB) to a custom tool. " \
                  "Returns an upload_url valid for one hour: PUT the file's bytes to it, for example " \
                  "`curl -sS -X PUT -T <file> '<upload_url>'`, then pass the upload_id with the same path in " \
                  "create_custom_tool's or update_custom_tool's `files`. A text file needs no upload: pass it " \
                  "there as `content`."
      audience :user
      tags :resources
      param :project_id, type: :integer, description: "Project id.", required: true
      param :path, type: :string, required: true,
                   description: "Where the file lands in the tool's container, under /workspace/ (for example " \
                                "/workspace/report). A path with no extension is made executable."
    end

    def self.issue(upload:, project:, user:, path:)
      verifier.generate({ "cache_id" => upload.id, "project_id" => project.id, "user_id" => user.id,
                          "path" => path }, expires_in: EXPIRES_IN, purpose: PURPOSE)
    end

    # Nil when the id was not issued here, has been altered, or has expired.
    def self.redeem(upload_id)
      verifier.verified(upload_id.to_s, purpose: PURPOSE)
    end

    def self.verifier = Rails.application.message_verifier(PURPOSE)

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::ToolsPolicy, project: project)

      path = params[:path].to_s.strip
      return error("path must start with /workspace/") unless path.match?(ToolFile::PATH_FORMAT)

      upload = Uploads::CacheUpload.mint(filename: File.basename(path))
      success(upload_id: self.class.issue(upload: upload, project: project, user: user, path: path),
              upload_url: CacheUploadUrl.call(upload, expires_in: EXPIRES_IN), method: "PUT",
              expires_in_seconds: EXPIRES_IN.to_i, path: path)
    end
  end
end

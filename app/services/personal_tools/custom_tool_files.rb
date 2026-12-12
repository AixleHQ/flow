# frozen_string_literal: true

module PersonalTools
  # The `files` param create_custom_tool and update_custom_tool share. Each
  # entry names a path and brings either text (`content`) or the upload_id of
  # bytes PUT through create_tool_file_upload, or drops the file with
  # `remove: true`. Files a call does not name stay as they are: a binary
  # cannot be sent back the way a list of ids can.
  module CustomToolFiles
    MAX_CONTENT_BYTES = 1.megabyte

    FILES_ITEMS = {
      type: "object",
      required: %w[path],
      properties: {
        path: { type: "string", description: "Where the file lands in the container, under /workspace/." },
        content: { type: "string", description: "The file's text, up to 1 MB." },
        upload_id: { type: "string", description: "From create_tool_file_upload, once the bytes are PUT." },
        remove: { type: "boolean", description: "true drops the file at this path." }
      }
    }.freeze

    FILES_DESCRIPTION = "Files written into the tool's container before its command runs. Each names a path " \
                        "under /workspace/ and brings `content` (text) or `upload_id` (a binary, from " \
                        "create_tool_file_upload), or `remove: true`. A path with no extension is made " \
                        "executable. Only the files named change."

    REQUIRED_CONFIG_ITEMS_DESCRIPTION = "Names of config items the tool needs; each reaches the container as " \
                                        "an environment variable of that name. Replaces the current list."

    class Invalid < StandardError; end

    private

    # The tool_files_attributes for params[:files], or nil when the call names
    # no files. Raises Invalid with a message for the caller.
    def tool_files_attributes(tool, project)
      return nil if params[:files].nil?

      existing = tool.tool_files.index_by(&:path)
      paths = []
      Array(params[:files]).map do |spec|
        spec = spec.to_h.stringify_keys
        path = spec["path"].to_s.strip
        raise Invalid, "every file needs a path" if path.empty?
        raise Invalid, "#{path} is named twice" if paths.include?(path)

        paths << path
        file_attributes(spec, path, existing[path], project)
      end
    end

    def file_attributes(spec, path, current, project)
      if ActiveModel::Type::Boolean.new.cast(spec["remove"])
        raise Invalid, "#{path} is not one of the tool's files" unless current

        return { "id" => current.id, "_destroy" => true }
      end

      { "id" => current&.id, "path" => path }.compact.merge(file_source(spec, path, project))
    end

    def file_source(spec, path, project)
      text = !spec["content"].nil?
      upload = spec["upload_id"].present?
      raise Invalid, "#{path}: pass content or upload_id, not both" if text && upload
      raise Invalid, "#{path}: pass content (text) or upload_id (from create_tool_file_upload)" unless text || upload

      text ? text_source(spec["content"].to_s, path) : upload_source(spec["upload_id"], path, project)
    end

    def text_source(content, path)
      if content.bytesize > MAX_CONTENT_BYTES
        raise Invalid, "#{path}: content is over 1 MB; upload it with create_tool_file_upload instead"
      end

      { "content" => content, "file" => nil }
    end

    # Handed to Shrine as cached-file data, the descriptor the UI sends after a
    # direct upload. Shrine re-reads size and type from the stored bytes.
    def upload_source(upload_id, path, project)
      claim = CreateToolFileUpload.redeem(upload_id)
      raise Invalid, "#{path}: upload_id is invalid or has expired; start again with create_tool_file_upload" \
        unless claim
      unless claim["project_id"] == project.id && claim["user_id"] == user.id && claim["path"] == path
        raise Invalid, "#{path}: upload_id was issued for another path, project or user"
      end

      upload = Uploads::CacheUpload.new(claim["cache_id"])
      raise Invalid, "#{path}: nothing has been uploaded for this upload_id yet; PUT the file to its upload_url first" \
        unless upload.uploaded?

      { "content" => nil,
        "file" => { id: upload.id, storage: "cache", metadata: { filename: File.basename(path) } }.to_json }
    end
  end
end

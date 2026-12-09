# frozen_string_literal: true

module PersonalTools
  # Where a personal-MCP caller PUTs the bytes of an upload slot (Uploads::CacheUpload).
  module CacheUploadUrl
    module_function

    def call(upload, expires_in: nil)
      upload.presigned_put_url(expires_in: expires_in) || local(upload)
    end

    # Locally the :cache storage cannot sign uploads, and the stand-in that
    # takes them is the one the browser uses — it needs a signed-in session.
    # Built by hand: url_for(host: Settings.domain) drops a port the domain
    # carries.
    def local(upload)
      path = Rails.application.routes.url_helpers.upload_api_v1_assets_path(key: upload.key)
      "#{Settings.protocol}://#{Settings.domain}#{path}"
    end
  end
end

# frozen_string_literal: true

# The other end of a PUT a FakeRuntime container makes to Uploads::ContainerTransfer's URL.
# The tests' memory storage signs nothing, so the URL is the application's, and its token
# says which storage the bytes belong in, as ContainerStorageController reads it.
module ContainerUploadHelper
  def receive_container_uploads(runtime)
    runtime.on_upload do |_path, url, content|
      token = Rack::Utils.parse_query(URI(url).query)["token"]
      target = Uploads::ContainerTransfer.resolve(token, method: "put")
      target.storage.upload(StringIO.new(content), target.id)
    end
  end
end

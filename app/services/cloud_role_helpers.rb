# frozen_string_literal: true

# The scripts a workflow step calls for its cloud roles: `aixle-aws-creds` for AWS OIDC,
# `aixle-google-token` for Google. The platform writes them into the container when a step
# with roles starts rather than relying on the image's copies, because a runner's image can
# be older than the platform (docs/design/google-integration.md §6.5). The sources are the
# image's own files under docker/base/cloud.
module CloudRoleHelpers
  DIR = "/workspace/.aixle/bin"
  SOURCE_DIR = Rails.root.join("docker/base/cloud")

  class NotWritten < StandardError; end

  module_function

  def path(name)
    "#{DIR}/#{name}"
  end

  def install!(runtime:, container_id:, name:, uid:, roles:)
    runtime.exec(container_id, [ "sh", "-c", "mkdir -p #{Shellwords.escape(DIR)}" ])
    return path(name) if runtime.write_file(container_id, path(name), SOURCE_DIR.join(name).read, mode: 0o755,
                                                                                                  uid: uid, gid: uid)

    raise NotWritten, "could not write #{name} into the container, so role#{'s' if roles.size > 1} " \
                      "#{roles.map(&:name).to_sentence} would not work"
  end
end

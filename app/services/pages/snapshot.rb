# frozen_string_literal: true

module Pages
  # Reads a folder of a running session's workspace as a gzipped tar: what
  # `page_create`, `page_publish` and `page_reply(canvas: true)` publish.
  class Snapshot
    class Failed < StandardError; end

    WORKSPACE = "/workspace"

    def self.read!(session, dir)
      new(session).read!(dir)
    end

    # The folder, as an absolute path under the workspace, or nil when it would
    # leave it.
    def self.workspace_path(dir)
      raw = dir.to_s.strip.delete_suffix("/")
      return nil if raw.empty?

      path = Pathname.new(raw.start_with?("/") ? raw : "#{WORKSPACE}/#{raw}").cleanpath.to_s
      path.start_with?("#{WORKSPACE}/") ? path : nil
    end

    def initialize(session)
      @session = session
    end

    def read!(dir)
      raise Failed, "The session's container is not running" if @session.container_id.blank?

      path = self.class.workspace_path(dir) or raise Failed, "The folder must be inside #{WORKSPACE}"
      archive = "/tmp/.flow-page-#{SecureRandom.hex(6)}.tar.gz"
      script = "test -d #{Shellwords.escape(path)} || { echo 'not a folder' >&2; exit 3; }; " \
               "tar --exclude=.git -C #{Shellwords.escape(path)} -czf #{archive} ."
      _out, err, code = runtime.exec(@session.container_id, [ "/bin/sh", "-c", script ], timeout: 60)
      raise Failed, "#{path} is not a folder" if code.to_i == 3
      raise Failed, "Could not pack #{path}: #{Array(err).join.strip.truncate(200)}" unless code.to_i.zero?

      read = runtime.read_file_result(@session.container_id, archive)
      runtime.exec(@session.container_id, [ "rm", "-f", archive ], timeout: 15)
      raise Failed, "Could not read #{path}: #{read.reason}" unless read.whole? && read.content

      read.content.b
    end

    private

    def runtime
      @runtime ||= ContainerRuntime.for_session(@session)
    end
  end
end

# frozen_string_literal: true

module Runners
  module Infrastructure
    module Gateway
      # What the platform tells a machine and an operator about itself: the URL its
      # gateway answers on, the binaries it serves and the limits it reports to a runner
      # (docs/design/agent-runtimes/DESIGN.md §6.3, runner/protocol/PROTOCOL.md §5.9).
      module Platform
        # One platform's binary: where the platform serves it and its digest.
        Binary = Data.define(:platform, :url, :sha256)

        module_function

        # This platform's own canonical URL (the one the app's mailers and integrations
        # use): what the install instructions and the install script send the live token to.
        def gateway_url
          "#{Settings.protocol}://#{Settings.domain}"
        end

        # The binaries the platform serves for `version`, from its own release endpoint
        # (GET /runner/v1/releases/:version/:platform), which redirects to the release asset.
        def binaries_for(version, gateway_url)
          Release::PLATFORMS.filter_map do |platform|
            pinned = Release.binary(version, platform)
            pinned && Binary.new(platform: platform, sha256: pinned.sha256,
                                 url: "#{gateway_url}/runner/v1/releases/#{ERB::Util.url_encode(version)}/#{platform}")
          end
        end

        # What the platform tells a runner about its limits. It is for the runner's log:
        # each upload slot of an op carries the `max_bytes` that binds that upload
        # (Gateway::ResultUploads). `tunnel` is there only when the platform offers the
        # interactive tunnel (Relay::TunnelTicket.config): it tells the runner when to
        # connect to the relay.
        def config
          { "upload_max_bytes" => ResultUploads.limit,
            "tunnel" => Relay::TunnelTicket.config }.compact
        end
      end
    end
  end
end

# frozen_string_literal: true

module Pages
  # Where `pages` proxies a page's App tab (§6.5): one fixed port of its page agent's
  # container, once the agent has opened the tab, only while that session runs. The port
  # is fixed so that a Kubernetes namespace's NetworkPolicy can let `pages` reach it.
  module AppTarget
    PORT = 7700

    module_function

    def available?(page)
      session = page.current_session
      page.app_open? && page.chat_enabled? && session.present? && session.ready? && session.container_id.present?
    end

    # The upstream URL, or nil when there is none to reach.
    def for(page)
      return nil unless available?(page)

      host = container_host(page.current_session)
      host && "http://#{host}:#{PORT}"
    end

    # A session on an external runner has no address `pages` can reach.
    def container_host(session)
      return nil if session.runner_id.present?

      runtime = ContainerRuntime.for_session(session)
      if runtime.is_a?(ContainerRuntime::KubernetesRuntime)
        handle = runtime.send(:resolve_handle, session.container_id)
        "#{handle.service_name}.#{handle.namespace}.svc.cluster.local"
      else
        "terminal-#{session.route_token}"
      end
    end
  end
end

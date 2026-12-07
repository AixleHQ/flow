# frozen_string_literal: true

module ContextBuilders
  class BmadMethod < Base
    # A workflow step's session carries no `bmad_enabled` in its own config: the
    # step decides, as it does for the install (SessionContextService).
    def applicable?
      SessionConfigResolver.new(session).resolve_bmad_enabled && !bmad_install_failed?
    end

    def build
      [
        section(
          tag: "bmad-method",
          priority: :info,
          content: bmad_context
        )
      ]
    end

    private

    def bmad_install_failed?
      session.context_metadata&.dig("bmad_install_status") == "failed"
    end

    def bmad_context
      skills_dir = BmadMethodInjector.skills_dir_for(session.agent_type)

      <<~MD.chomp
        ## BMAD Method

        BMAD Method #{BmadMethodInjector::BMAD_METHOD_VERSION} is installed and set up in this session (modules: #{BmadMethodInjector.modules_for(session).join(', ')}).

        - **Skills:** `/workspace/#{skills_dir}/bmad-*`. Call them by name, such as `bmad-agent-pm` or `bmad-build-auto`; the `bmad` skill answers what to run next.
        - **Configuration:** `/workspace/_bmad/config.toml`, with Flow's settings in `/workspace/_bmad/custom/config.toml`. Flow installs and sets up BMAD for every session: do not run `bmad setup` or `npx bmad-method`.
        - **Output:** BMAD writes its documents and tickets under `/workspace/outputs/`.#{document_language_rule}
        - BMAD's scripts run through `uv`, which is installed.
      MD
    end

    # BMAD 6 took a document language at install; BMAD 7 has no such setting and
    # writes in the language of the conversation, which follows the member.
    def document_language_rule
      language = session.project&.preferred_artifacts_language
      return "" if language.blank?

      "\n- **Document language:** write every BMAD document and ticket in `#{language}`, the project's " \
        "artifacts language, whatever language you speak with the user in."
    end
  end
end

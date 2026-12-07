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
          content: session.bmad_legacy? ? legacy_context : bmad_context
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

        BMAD Method #{session.bmad_version} is installed and set up in this session (modules: #{BmadMethodInjector.modules_for(session).join(', ')}).

        - **Skills:** `/workspace/#{skills_dir}/bmad-*`. Call them by name, such as `bmad-agent-pm` or `bmad-build-auto`; the `bmad` skill answers what to run next.
        - **Configuration:** `/workspace/_bmad/config.toml`, with Flow's settings in `/workspace/_bmad/custom/config.toml`. Flow installs and sets up BMAD for every session: do not run `bmad setup` or `npx bmad-method`.
        - **Output:** BMAD writes its documents and tickets under `/workspace/outputs/`.
        - BMAD's scripts run through `uv`, which is installed.
      MD
    end

    def legacy_context
      <<~MD.chomp
        ## BMAD Method

        This session has **BMAD Method** enabled. BMAD provides AI-native project management workflows, slash-commands, and structured artifact generation.

        ### BMAD Files

        - **BMAD root:** `/workspace/_bmad/`
        - **Core config:** `/workspace/_bmad/core/config.yaml`
        - **Modules:** #{session.bmad_modules.join(', ')}

        ### Output Rules

        - All BMAD-generated artifacts must be saved to `/workspace/outputs/`
        - Follow the artifact templates and naming conventions defined in the BMAD config

        ### Usage

        - Use BMAD slash-commands as defined in your agent configuration
        - Refer to `/workspace/_bmad/` for available agents, workflows, and templates
        - Generated documents and artifacts go to `/workspace/outputs/`
      MD
    end
  end
end

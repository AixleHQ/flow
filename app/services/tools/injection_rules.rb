# frozen_string_literal: true

module Tools
  # Named session predicates for the plumbing tools that stay automatic in
  # TerminalSession#available_tools. Closed vocabulary: the DSL rejects
  # unknown rule names at class-load time.
  module InjectionRules
    # Plumbing only (docs/design/tool-attachment.md §2.1). Every other tool is
    # served when a workflow, a step or the session itself attached it.
    RULES = {
      # finish_session, fail_session, list_sub_steps, mark_sub_step — how a
      # session ends and reports progress. Served to every session.
      any_session: ->(_ctx) { true },
      # read_tool_result — the only way to poll the result of a container tool
      # the session attached.
      container_tools_present: ->(ctx) { ctx.candidate_tools.any? { |t| t.execution_mode.container? } },
      # get_config_item — served only where an attachment already authorized it.
      # Resolved through SessionConfigResolver so a workflow step sees the items
      # its workflow/step named, not just the (empty) session association.
      config_items_attached: lambda { |ctx|
        ctx.session.present? && SessionConfigResolver.new(ctx.session).agent_readable_config_item_ids.any?
      },
      # page_reply — how a page's agent answers (docs/design/interactive-pages.md §6.5).
      page_agent: ->(ctx) { ctx.session&.page_agent? || false },
      # review_complete — an interactive session that may open a review closes it on its
      # person's word; nothing else closes it (§6.9). An automatic session never gets it.
      review_opener: lambda { |ctx|
        ctx.session&.mode.to_s == "interactive" && ctx.candidate_tools.any? { |tool| tool.name == "request_review" }
      },
      # page_publish — a session with a page to edit, or one that may make one: a tool
      # list is read once at start, so page_create cannot bring page_publish later.
      page_editor: lambda { |ctx|
        session = ctx.session
        next false unless session&.persisted?

        session.page_agent? || session.session_pages.exists?(access: "edit") ||
          ctx.candidate_tools.any? { |tool| tool.name == "page_create" }
      }
    }.freeze

    def self.fetch(rule)
      RULES.fetch(rule.to_sym)
    end
  end
end

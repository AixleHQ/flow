# frozen_string_literal: true

module PersonalTools
  # The catalog for code mode: TypeScript declarations of the tools a script can call.
  class SearchTools < Base
    DECLARED = 4
    MENTIONED = 8
    VERBS = %w[list get create update delete set add remove install uninstall search read].freeze

    tool do
      display_name "Search Tools"
      description "Find the Flow tools an execute / execute_read script can call, as TypeScript declarations: " \
                  "the arguments `flow.<tool_name>(args)` takes and the type its result resolves to " \
                  "(`unknown` where the tool declares none — look at one result before relying on its shape). " \
                  "Search by words (\"failed step run\", \"board task\") to declare the best few and name the " \
                  "rest, or pass exact `names`; with neither, lists every tool name by area."
      audience :user
      tags :code
      read_only
      param :query, type: :string, description: "Words to match against tool names, descriptions and areas."
      param :names, type: :array, items: { type: "string" }, description: "Exact tool names to declare."
    end

    def execute
      defs = Tools::PersonalMCP.definitions_for(user).reject { |d| Execute::CODE_MODE_TOOLS.include?(d.name) }
      return { exit_code: 0, stdout: index(defs), stderr: "" } if params[:names].blank? && params[:query].blank?

      if params[:names].present?
        picked = defs.select { |d| Array(params[:names]).include?(d.name) }
        others = []
      else
        picked, others = ranked(defs, params[:query].to_s).then { |hits| [ hits.first(DECLARED), hits.drop(DECLARED) ] }
      end
      return error("No tool matches. Call search_tools with no arguments for the full list.") if picked.empty?

      { exit_code: 0, stdout: [ Tools::CodeMode::Declarations.render(picked), mentions(others) ].compact.join("\n\n"), stderr: "" }
    end

    private

    # Words in the name count most and a name word the query does not mention counts against it, so
    # "workflow run" ranks list_workflow_runs over update_workflow_step. Read tools win ties: most
    # scripts answer questions.
    def ranked(defs, query)
      words = stems(query)
      scored = defs.map do |defn|
        name_words = stems(defn.name.tr("_", " ")) - VERBS
        text = stems("#{defn.description} #{defn.tags.join(' ')}")
        hits = (words & name_words).size
        score = (3 * hits) - (name_words - words).size + (words & text).size
        score += 1 if defn.annotations["readOnlyHint"]
        [ defn, hits.positive? || (words & text).any? ? score : nil ]
      end
      scored.select(&:last).sort_by { |defn, score| [ -score, defn.name ] }.first(DECLARED + MENTIONED).map(&:first)
    end

    def stems(text) = text.downcase.scan(/[a-z0-9]+/).map { |w| w.delete_suffix("s") }.uniq

    # Weaker matches by name and first sentence only, so a search costs a few kilobytes; `names`
    # declares any of them in full.
    def mentions(defs)
      return if defs.empty?

      lines = defs.map { |defn| "// #{defn.name}: #{defn.description.to_s[/\A.*?[.!?](?=\s|\z)/m] || defn.description}" }
      [ "// Also matching — pass `names` to declare:", *lines ].join("\n")
    end

    def index(defs)
      defs.group_by { |d| d.tags.first.to_s.presence || "other" }.sort.map do |tag, group|
        "#{tag}: #{group.map(&:name).join(', ')}"
      end.join("\n")
    end
  end
end

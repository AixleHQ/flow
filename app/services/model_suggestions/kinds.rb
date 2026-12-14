# frozen_string_literal: true

module ModelSuggestions
  # The sixteen kinds of work a step is rated on, worded as the classifier is asked them. The wording
  # is the one the rule was measured with (docs/design/workflow-model-recommendations.md §5):
  # rewording a question changes the ratings, so it also bumps VERSION, which keys the cache.
  #
  # `group` is the capability group of config/model_scores.json. A deciding kind rated NEEDED or
  # more rules out a model that is weak in its group; the others are left to the difficulty.
  module Kinds
    VERSION = 1
    NEEDED = 0.7

    Kind = Data.define(:id, :label, :group, :deciding, :definition)

    ALL = [
      Kind.new("code_write", "writes code", "coding", true,
               "Writing or changing source code, scripts or configuration in a repository, and making it work: " \
               "running it, running tests, fixing what fails."),
      Kind.new("code_read", "reads code", "coding", true,
               "Reading and understanding existing code without necessarily changing it: reviewing a diff, tracing " \
               "data flow, finding bugs or vulnerabilities in code, designing changes grounded in a codebase."),
      Kind.new("frontend", "UI", "frontend", true,
               "Building or specifying user interfaces: HTML/CSS, components, layout, visual design, UI specs and mockups."),
      Kind.new("computer", "desktop GUI", "computer", true,
               "Operating a desktop GUI by clicking, typing and reading screenshots (not a browser driven from code)."),
      Kind.new("browser", "browser", "browser", true,
               "Driving a real web browser or browsing the web: navigating sites, clicking, filling forms, checking " \
               "pages, web searches."),
      Kind.new("tools", "tools", "tools", false,
               "Calling many different tools, APIs, CLIs or MCP servers in the right order is a main part of the work " \
               "(not just reading the card and posting a comment)."),
      Kind.new("research", "research", "research", true,
               "Searching many sources and synthesising what they say into findings with citations."),
      Kind.new("data", "data", "data", true,
               "Querying or analysing data: SQL, analytics APIs, metrics, spreadsheets, statistics, comparisons over time."),
      Kind.new("docs", "documents", "docs", true,
               "Extracting information from documents that are not plain text: PDFs, images, screenshots, scanned or " \
               "formatted files, spreadsheets."),
      Kind.new("writing", "writing", "writing", false,
               "The step's main output is text for people (a report, PRD, brief, announcement) whose value depends on " \
               "how well it is written and structured."),
      Kind.new("facts", "facts", "facts", false,
               "Establishing facts from outside sources where a wrong or invented fact is the main risk: figures, " \
               "citations, claims about companies, products or the world."),
      Kind.new("longctx", "long inputs", "longctx", false,
               "Holding a very large input in mind at once: a whole codebase, a spec of dozens of pages, large logs or " \
               "many documents together."),
      Kind.new("reason", "reasoning", "reason", false,
               "Hard multi-step reasoning: planning, prioritising under constraints, root-cause analysis, logic, " \
               "weighing trade-offs."),
      Kind.new("work", "domain work", "work", false,
               "Professional domain judgement: product management, business analysis, finance, legal, operations."),
      Kind.new("security", "security", "security", true,
               "Security expertise: finding vulnerabilities, threat modelling, CVE triage, proofs of concept, patching " \
               "vulnerabilities."),
      Kind.new("autonomy", "long autonomy", "autonomy", false,
               "Running for a long time alone: dozens of actions, often more than half an hour, with no person to ask, " \
               "recovering from errors to finish the whole task.")
    ].freeze

    # The difficulty question's levels, in order: the answer is the expected level, 0 to 2.
    DIFFICULTY = [
      [ "simple", "Routine: few actions, little judgement; a small cheap model would do it." ],
      [ "moderate", "Several actions and some judgement; a mid-tier model is enough." ],
      [ "hard", "Long or open-ended, deep reasoning or debugging; needs a frontier model." ]
    ].freeze

    GROUP_LABELS = {
      "coding" => "Coding", "frontend" => "UI", "computer" => "Desktop GUI", "browser" => "Browser",
      "tools" => "Tool use", "research" => "Research", "data" => "Data", "docs" => "Reading documents",
      "writing" => "Writing", "facts" => "Facts", "longctx" => "Long inputs", "reason" => "Reasoning",
      "work" => "Domain work", "security" => "Security", "autonomy" => "Long autonomy"
    }.freeze

    BY_ID = ALL.index_by(&:id).freeze
  end
end

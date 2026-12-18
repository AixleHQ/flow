# frozen_string_literal: true

module Templates
  # The board part of an install plan: what becomes of each template board,
  # which template columns reuse a project column of the same name, and which
  # reused columns already run another workflow (docs/design/company-templates.md §6.2).
  #
  # Into a project with no board every template board installs as it is. Into a
  # project with boards each template board needs a choice, `new` or `merge`,
  # and nothing is assumed; a new board needs a name and a key the project does
  # not use. An update of an earlier install (`replace`) chooses for itself.
  class BoardPlanner
    WORKFLOW_CHOICES = %w[project template].freeze

    # action: new | merge, nil while nobody chose. target: the project board a merge
    # goes into. errors: why the choice cannot install, in Boards' own words.
    Choice = Struct.new(:key, :name, :columns, :action, :target_key, :target, :install_name, :install_key, :errors,
                        keyword_init: true) do
      def label = "#{name} (#{key})"
      def open? = action.nil? || (action == "merge" && target_key.blank?)
      def ready? = !open? && errors.empty?

      def to_h
        { key: key, name: name, columns: columns, action: action, target_board: target&.key,
          install_name: install_name, install_key: install_key, errors: errors }.compact
      end
    end

    # A reused column that already runs a workflow other than the template's.
    # choice: project (the column keeps its workflow; the template's installs on no
    # column) | template (the column runs the template's), nil while nobody chose.
    WorkflowConflict = Struct.new(:column, :column_name, :column_id, :project_workflow, :template_workflow, :choice,
                                  keyword_init: true) do
      def to_h
        { column: column, column_name: column_name, column_id: column_id,
          project_workflow: { id: project_workflow.id, name: project_workflow.name },
          template_workflow: template_workflow, choice: choice }
      end
    end

    BoardRef = Data.define(:name, :key)

    # @param choices [Hash{String => Hash}] template board key => { action, target_board, name, key },
    #   or just the action
    # @param workflow_choice [Hash{String => String}] column key => project | template
    def initialize(plan, user:, choices:, workflow_choice:, resolutions:, replace:)
      @plan = plan
      @package = plan.package
      @project = plan.project
      @user = user
      @choices = choices.to_h.transform_keys { |key| key.to_s.strip.upcase }
      @workflow_choice = workflow_choice.to_h.stringify_keys
      @resolutions = resolutions
      @replace = replace
    end

    def call
      @plan.board_action = board_action
      if @plan.board_action == "skip"
        @plan.warnings << "You cannot change this project's boards, so the board part of this template is skipped."
      end
      plan_columns
      return if %w[none skip].include?(@plan.board_action)

      @plan.project_boards = @project ? @project.boards.to_a : []
      @plan.boards = @package.boards.map { |board| @plan.board_action == "create" ? as_is(board) : chosen(board) }
      check_new_boards if @plan.board_action == "choose"
      plan_workflow_conflicts
    end

    # The open choices and the refusals, one line each, for the error an agent reads.
    def self.open_choices(plan)
      targets = plan.project_boards.map { |board| "#{board.key} (#{board.name})" }.join(", ")
      lines = plan.boards.filter_map do |choice|
        if choice.open?
          columns = choice.columns.map { |key| plan.package.columns.find { |c| c["key"] == key }&.dig("name") || key }
          "Template board #{choice.label}, columns #{columns.join(', ')}: choose \"new\" (a board of its own, " \
            "\"name\" and \"key\" default to #{choice.name} and #{choice.key}) or \"merge\" with \"target_board\" " \
            "one of #{targets}."
        elsif choice.errors.any?
          "Template board #{choice.label}: #{choice.errors.join(' ')}"
        end
      end
      lines + plan.workflow_conflicts.select { |conflict| conflict.choice.nil? }.map do |conflict|
        "Column #{conflict.column_name} (#{conflict.column}) runs #{conflict.project_workflow.name} in this project, and " \
          "the template runs #{conflict.template_workflow} there: choose \"project\" to keep #{conflict.project_workflow.name} " \
          "(#{conflict.template_workflow} installs on no column) or \"template\" to run #{conflict.template_workflow}."
      end
    end

    private

    def board_action
      if @package.boards.empty? then "none"
      elsif @project.nil? then "create"
      elsif !writable? then "skip"
      elsif @project.boards.exists? then "choose"
      else "create"
      end
    end

    def writable?
      Web::Company::Projects::BoardsPolicy.new(ProjectContext.new(@user, {}, project: @project), @project).update?
    end

    # column_map: column key => the id of the project column of the same name, or
    # "create"; nil for every column when the boards are skipped.
    def plan_columns
      @package.columns.each do |column|
        @plan.column_map[column["key"]] = @plan.board_action == "skip" ? nil : existing_column(column)&.id || "create"
      end
    end

    def existing_column(column)
      return unless @project

      chosen_id = @resolutions["columns.#{column['key']}"]
      (@project.board_columns.find_by(id: chosen_id) if chosen_id.present?) || @project.board_columns.named(column["name"]).first
    end

    def as_is(board)
      Choice.new(key: board["key"], name: board["name"], columns: board["columns"], action: "new",
                 install_name: board["name"], install_key: board["key"], errors: [])
    end

    def chosen(board)
      given = @choices[board["key"]]
      given = given.is_a?(Hash) ? given.to_h.stringify_keys : { "action" => given.to_s }
      return automatic(board) if @replace && given["action"].blank?

      choice = Choice.new(key: board["key"], name: board["name"], columns: board["columns"], errors: [])
      case given["action"]
      when "new"
        choice.action = "new"
        choice.install_name = given["name"].to_s.strip.presence || board["name"]
        choice.install_key = given["key"].to_s.strip.upcase.presence || board["key"]
      when "merge"
        choice.action = "merge"
        choice.target_key = given["target_board"].to_s.strip.upcase.presence
        choice.target = @plan.project_boards.find { |project_board| project_board.key == choice.target_key }
        choice.errors << Boards::UnknownBoard.new(choice.target_key, @plan.project_boards).message if choice.target_key && !choice.target
      end
      choice
    end

    # An update merges a template board into the project board of its key or name,
    # or into the only board when both have one (a project installed before
    # templates carried keys has "Default"); any other template board is new.
    def automatic(board)
      boards = @plan.project_boards
      target = boards.find { |b| b.key == board["key"] } || boards.find { |b| b.name.casecmp?(board["name"]) }
      target ||= boards.first if boards.one? && @package.boards.one?
      return as_is(board) unless target

      Choice.new(key: board["key"], name: board["name"], columns: board["columns"], action: "merge",
                 target_key: target.key, target: target, errors: [])
    end

    def check_new_boards
      claimed = []
      @plan.boards.select { |choice| choice.action == "new" }.each do |choice|
        others = @plan.project_boards + claimed
        holder = others.find { |board| board.name.strip.casecmp?(choice.install_name) }
        choice.errors << Boards::BoardNameTaken.new(holder).message if holder
        key_error = key_error(choice.install_key, others)
        choice.errors << key_error if key_error
        claimed << BoardRef.new(name: choice.install_name, key: choice.install_key)
      end
    end

    def key_error(key, others)
      if !key.match?(Board::KEY_FORMAT) then Boards::KeyMalformed.new.message
      elsif Board::RESERVED_KEYS.include?(key) then Boards::KeyReserved.new(key).message
      elsif (holder = others.find { |board| board.key == key }) then Boards::KeyTaken.new(key, holder).message
      end
    end

    # A column runs one workflow (one ColumnWorkflowBinding per column), so a
    # template column trigger on a reused column that runs another workflow is a
    # choice. A workflow an update rewrites keeps its triggers, so it asks nothing.
    def plan_workflow_conflicts
      @package.section("triggers").each do |trigger|
        next unless trigger["kind"] == "column"

        column_id = @plan.column_map[trigger["column"]]
        item = @plan.item("workflows", trigger["workflow"])
        next unless column_id.is_a?(Integer) && item && item.action != "replace"

        binding = ColumnWorkflowBinding.includes(:workflow, :board_column).find_by(board_column_id: column_id) or next
        choice = @workflow_choice[trigger["column"]].presence_in(WORKFLOW_CHOICES) || ("project" if @replace)
        @plan.workflow_conflicts << WorkflowConflict.new(
          column: trigger["column"], column_name: binding.board_column.name, column_id: column_id,
          project_workflow: binding.workflow, template_workflow: item.install_name || item.name, choice: choice
        )
      end
    end
  end
end

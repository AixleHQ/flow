# frozen_string_literal: true

module Boards
  # Creates a board or changes one: its name, key and ordered columns. The UI's
  # New board and Board settings dialogs, the REST /boards endpoint and the MCP
  # create_board and update_board tools all go through here, so they refuse the
  # same things with the same words (docs/design/multi-boards.md).
  #
  # `column_ids` replaces the board's columns, in order; `new_columns`
  # ([{name, purpose}]) creates project columns placed after them. A board
  # keeps at least one column. An update names the version it read: a board
  # changed since then raises BoardConflict instead of dropping the other change.
  class Compose
    def initialize(project, actor: nil, actor_type: :human, source: "ui")
      @project = project
      @actor = actor
      @actor_type = actor_type
      @source = source
    end

    def create!(name:, key: nil, column_ids: nil, new_columns: nil)
      raise NoBoard unless @project.boards.exists?

      board = @project.boards.new(name: name.to_s, key: key.presence)
      columns = resolve_columns(Array(column_ids))
      new_columns = normalize_new_columns(new_columns)
      raise NoColumns if columns.empty? && new_columns.empty?

      Board.transaction(requires_new: true) do
        save!(board)
        place!(board, columns, new_columns)
        record(board, "board_created", name: board.name, key: board.key)
      end
      Telemetry.board_created(board, source: @source)
      BoardRefresh.request_project(@project)
      board
    end

    def update!(board, version:, name: nil, key: nil, column_ids: nil, new_columns: nil)
      Board.transaction(requires_new: true) do
        board.lock!
        raise BoardConflict.new(board) unless version.to_s == board.lock_version.to_s

        before = { name: board.name, key: board.key }
        board.name = name.to_s unless name.nil?
        board.key = key.to_s unless key.nil?
        columns_given = !column_ids.nil? || !new_columns.nil?
        if columns_given
          columns = column_ids.nil? ? board.ordered_columns.to_a : resolve_columns(Array(column_ids))
          new_columns = normalize_new_columns(new_columns)
          raise NoColumns if columns.empty? && new_columns.empty?
        end

        renamed = board.changed?
        save!(board) if renamed
        if columns_given
          place!(board, columns, new_columns)
          bump_version(board) unless renamed
        end
        record(board, "board_updated", **changes(before, board)) if renamed || columns_given
      end
      BoardRefresh.request_project(@project)
      board.reload
    end

    private

    def resolve_columns(ids)
      resolver = Resolver.new(@project)
      ids.map(&:to_i).uniq.map do |id|
        resolver.column_by_id(id) || raise(ActiveRecord::RecordNotFound, "Column #{id} not found in this project")
      end
    end

    def normalize_new_columns(list)
      Array(list).map { |c| c.respond_to?(:to_h) ? c.to_h.symbolize_keys : { name: c } }
                 .map { |c| { name: c[:name].to_s.strip, purpose: c[:purpose].presence } }
    end

    def save!(board)
      raise NameRequired if board.name.blank?

      board.save!
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      raise board_error(board)
    end

    # The first refusal the user can act on, in the order the dialog shows its fields.
    def board_error(board)
      others = @project.boards.where.not(id: board.id)
      if (taken = others.find_by("lower(name) = lower(?)", board.name.to_s.strip))
        BoardNameTaken.new(taken)
      elsif board.key.blank? || !board.key.match?(Board::KEY_FORMAT)
        KeyMalformed.new
      elsif Board::RESERVED_KEYS.include?(board.key)
        KeyReserved.new(board.key)
      elsif (holder = others.find_by(key: board.key))
        KeyTaken.new(board.key, holder)
      else
        ActiveRecord::RecordInvalid.new(board)
      end
    end

    def place!(board, columns, new_columns)
      created = new_columns.map { |c| create_column!(c) }
      ids = (columns + created).map(&:id)
      board.board_column_placements.where.not(board_column_id: ids).delete_all
      held = board.board_column_placements.pluck(:board_column_id)
      top = board.board_column_placements.maximum(:position).to_i
      (ids - held).each_with_index do |id, index|
        board.board_column_placements.create!(board_column_id: id, project: @project, position: top + index + 1)
      end
      board.board_column_placements.reset
      board.reorder_columns!(ids)
    end

    def create_column!(attrs)
      @project.board_columns.create!(name: attrs[:name], purpose: attrs[:purpose])
    rescue ActiveRecord::RecordInvalid => e
      raise Columns.taken_error(@project, attrs[:name]) || e
    rescue ActiveRecord::RecordNotUnique
      raise Columns.taken_error(@project, attrs[:name])
    end

    def bump_version(board)
      Board.where(id: board.id).update_all("lock_version = lock_version + 1")
    end

    def changes(before, board)
      { name: board.name, key: board.key }.tap do |meta|
        meta[:previous_name] = before[:name] if before[:name] != board.name
        meta[:previous_key] = before[:key] if before[:key] != board.key
      end
    end

    def record(board, event_type, **metadata)
      BoardActivity.create!(project: @project, event_type: event_type, actor: @actor, actor_type: @actor_type,
                            metadata: metadata.merge(board_id: board.id))
    end
  end
end

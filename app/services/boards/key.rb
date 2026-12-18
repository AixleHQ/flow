# frozen_string_literal: true

module Boards
  # A board's key: 2–5 upper-case letters or digits, unique in the project, MAP
  # reserved. The frontend derives keys the same way (boardKey.ts) and shares
  # these test vectors.
  module Key
    module_function

    # The key a name gives: its first three ASCII letters or digits, upcased,
    # with a digit 2–9 appended while that key is taken or reserved. Nil when
    # the name gives fewer than two characters or every digit is taken.
    def derive(name, taken: [])
      base = name.to_s.upcase.scan(/[A-Z0-9]/).first(3).join
      return nil if base.length < 2

      unavailable = taken.map { |key| key.to_s.upcase }.to_set | Board::RESERVED_KEYS
      return base unless unavailable.include?(base)

      (2..9).each do |digit|
        candidate = base.length < 5 ? "#{base}#{digit}" : "#{base[0, 4]}#{digit}"
        return candidate unless unavailable.include?(candidate)
      end
      nil
    end

    # The key as stored, after checking it for a board of `project` (`board`
    # when the key is changed on an existing board).
    def validate!(key, project:, board: nil)
      key = key.to_s.strip.upcase
      raise KeyMalformed unless key.match?(Board::KEY_FORMAT)
      raise KeyReserved, key if Board::RESERVED_KEYS.include?(key)

      other = project.boards.where(key: key).where.not(id: board&.id).first
      raise KeyTaken.new(key, other) if other

      key
    end
  end
end

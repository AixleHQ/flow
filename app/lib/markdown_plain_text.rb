# frozen_string_literal: true

# Markdown as the words a reader sees, for places that show text unrendered: an Inbox quote.
# It drops markup, keeps every word, and is not a parser: an odd construct may keep a stray mark.
module MarkdownPlainText
  BLOCK_RULES = [
    [ /^\s*(?:```|~~~).*$/, "" ],
    [ /^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)*\|?\s*$/, "" ],
    [ /^\s*(?:[-*_]\s*){3,}$/, "" ],
    [ /^\s{0,3}\#{1,6}\s+/, "" ],
    [ /^\s*(?:>\s?)+/, "" ],
    [ /^\s*(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?/, "" ]
  ].freeze

  INLINE_RULES = [
    [ /!\[([^\]]*)\]\([^)]*\)/, '\1' ],
    [ /\[([^\]]+)\]\([^)]*\)/, '\1' ],
    [ /<(https?:[^>\s]+)>/, '\1' ],
    [ /`+([^`]+)`+/, '\1' ],
    [ /(?<!\\)(\*\*|__)(?=\S)(.+?)(?<=[^\s\\])\1/, '\2' ],
    [ /(?<![\w*\\])\*(?=\S)(.+?)(?<=[^\s\\])\*(?![\w*])/, '\1' ],
    [ /(?<![\w\\])_(?=\S)(.+?)(?<=[^\s\\])_(?!\w)/, '\1' ],
    [ /(?<!\\)~~(?=\S)(.+?)(?<=[^\s\\])~~/, '\1' ],
    [ /\s*\|\s*/, " " ],
    [ /\\([\\`*_{}\[\]()#+\-.!>|~])/, '\1' ]
  ].freeze

  module_function

  def strip(text)
    lines = text.to_s.lines.map do |line|
      BLOCK_RULES.reduce(line) { |out, (pattern, replacement)| out.sub(pattern, replacement) }
    end
    INLINE_RULES.reduce(lines.join) { |out, (pattern, replacement)| out.gsub(pattern, replacement) }
  end
end

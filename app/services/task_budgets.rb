# frozen_string_literal: true

# Task budgets: caps on the time, cost, tokens and runs a task may spend
# (docs/design/task-budgets.md).
module TaskBudgets
  MEASURES = %i[time cost tokens runs].freeze

  # A limit was refused: the message says why.
  Invalid = Class.new(StandardError)

  # What a measure's column holds and how it reads: time in seconds, cost in cents.
  module Measure
    NOUNS = { time: "time", cost: "cost", tokens: "tokens", runs: "runs" }.freeze

    module_function

    def noun(measure) = NOUNS.fetch(measure.to_sym)

    def format(measure, value)
      case measure.to_sym
      when :time then format_seconds(value)
      when :cost then format_cents(value)
      when :tokens then format_tokens(value)
      when :runs then value == 1 ? "1 run" : "#{value} runs"
      end
    end

    def format_seconds(seconds)
      return "#{seconds} s" if seconds < 60
      return "#{trim(seconds / 60.0)} min" if seconds < 3600

      "#{trim(seconds / 3600.0)} h"
    end

    def format_cents(cents)
      cents % 100 == 0 ? "$#{cents / 100}" : "$#{Kernel.format('%.2f', cents / 100.0)}"
    end

    def format_tokens(tokens)
      return tokens.to_s if tokens < 1000
      return "#{trim(tokens / 1000.0)}k" if tokens < 1_000_000

      "#{trim(tokens / 1_000_000.0)}M"
    end

    def trim(number) = number.round(1).to_s.sub(/\.0\z/, "")
  end
end

# frozen_string_literal: true

# One tool's counters in the task statistics (`TaskStatistics::ToolUsage::ToolRow`).
class ToolRowResource < ApplicationResource
  typelize "string"
  attribute :tool_name, &:tool_name

  typelize "number"
  attribute :calls, &:calls

  typelize "number"
  attribute :failures, &:failures

  typelize "number"
  attribute :duration_ms, &:duration_ms
end

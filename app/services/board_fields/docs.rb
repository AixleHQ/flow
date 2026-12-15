# frozen_string_literal: true

module BoardFields
  # How the board tools describe a `fields` parameter, kept in one place so the workflow
  # tools and the personal MCP tools tell agents the same thing.
  module Docs
    WRITE_PARAM = "Values of the board's own fields, keyed by field key " \
                  "(e.g. {\"start_date\": \"2026-12-31\", \"hours\": 12, \"stage\": \"pilot\"}). " \
                  "Dates are YYYY-MM-DD, numbers are numbers, an enum takes one of its choices. " \
                  "Keys left out keep their value; null or \"\" clears one."

    FILTER_PARAM = "Filter by the board's own fields, keyed by field key. A value matches exactly " \
                   "({\"stage\": \"pilot\"}), a list matches any of it, and an object combines operators: " \
                   "eq, gt, gte, lt, lte (number and date fields), in (a list), contains (text fields), " \
                   "empty (true or false). Example: {\"start_date\": {\"lte\": \"2026-12-31\"}, \"hours\": {\"gt\": 4}}."
  end
end

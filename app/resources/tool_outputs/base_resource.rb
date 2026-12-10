# frozen_string_literal: true

module ToolOutputs
  # Shapes the JSON an MCP tool returns. Unlike ApplicationResource the keys stay snake_case:
  # an agent reads the same names as the columns and the tool params. Typelizer's
  # :tool_outputs writer (config/initializers/typelizer.rb) picks these up, and
  # `bin/rails tools:output_schemas` turns their schemas into each tool's outputSchema.
  class BaseResource
    include Alba::Resource
    include Typelizer::DSL
  end
end

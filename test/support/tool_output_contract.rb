# frozen_string_literal: true

# Holds every personal tool that declares `returns` to its outputSchema in every test that runs it.
# A client that validates structuredContent against the schema refuses a result the schema does not
# describe, so a wrong schema breaks the tool for that client while its own tests stay green.
# Raised as a Minitest::Assertion, outside StandardError, so a handler's rescue cannot swallow it.
module ToolOutputContract
  def success(payload)
    result = super
    schema = self.class.tool_definition.output_schema
    return result unless schema

    errors = MCP::Tool::OutputSchema.new(schema).send(:fully_validate, JSON.parse(result[:stdout]))
    raise Minitest::Assertion, "#{self.class.tool_definition.name} returned what its outputSchema rejects: " \
                               "#{errors.first(5).join('; ')}" if errors.any?

    result
  end
end

PersonalTools::Base.prepend(ToolOutputContract)

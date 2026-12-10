# frozen_string_literal: true

require "test_helper"

# config/tool_output_schemas.json against the registry. Whether a result meets its schema is checked
# in every tool test (test/support/tool_output_contract.rb); this checks the schemas themselves.
class Tools::OutputSchemasTest < ActiveSupport::TestCase
  test "every tool that declares returns has a committed schema, and every committed schema has its tool" do
    declared = Tools::Registry.definitions.values.select(&:output_spec).map(&:name).sort

    assert_equal declared, Tools::OutputSchemas.committed.keys.sort,
                 "Run `docker compose exec -T web bin/rails tools:output_schemas` and commit the result"
  end

  # The gem refuses a tool whose schema it cannot compile, and the server drops a refused tool from
  # tools/list rather than fail the request: a bad schema would hide its tool.
  test "every committed schema compiles as an MCP outputSchema and as a TypeScript declaration" do
    Tools::OutputSchemas.committed.each do |name, schema|
      assert_equal "object", MCP::Tool::OutputSchema.new(schema).to_h[:type], "#{name}: a result is a JSON object"
    end

    declared = Tools::CodeMode::Declarations.render(Tools::Registry.definitions.values.select(&:output_spec))
    assert_no_match(/Promise<unknown>/, declared)
  end
end

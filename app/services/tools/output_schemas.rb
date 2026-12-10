# frozen_string_literal: true

module Tools
  # Each tool's MCP outputSchema, compiled from its `returns` declaration and the Typelizer schemas
  # of the Alba resources it names.
  #
  # Typelizer's DSL only records types in development (or with TYPELIZER=true), so the schemas are
  # generated there and committed, like app/frontend/types/generated: production reads the file and
  # never runs Typelizer.
  #
  # A `returns` spec is one of:
  #   "ToolOutputs::StepRunResource"   a resource from the :tool_outputs writer, keys as written
  #   "BoardTaskResource"              an app resource rendered with `snake_keys: true`
  #   :integer, :string?, :any, ...    a scalar (`?` adds null); :object is any object, :any anything
  #   [ spec ]                         an array of spec
  #   { key: spec, ... }               an object; every key required unless wrapped in optional()
  #   optional(spec), nullable(spec), all_of(spec, ...), enum("a", "b")   (DefinitionDSL helpers)
  module OutputSchemas
    FILE = Rails.root.join("config/tool_output_schemas.json")
    REF_PREFIX = "#/components/schemas/"
    SCALARS = %w[integer number string boolean object].freeze

    Optional = Data.define(:spec)
    Nullable = Data.define(:spec)
    AllOf = Data.define(:specs)
    Enum = Data.define(:values)

    class << self
      def for(tool_name)
        committed[tool_name.to_s]
      end

      def committed
        @committed ||= FILE.exist? ? JSON.parse(FILE.read, freeze: true) : {}.freeze
      end

      def reset!
        @committed = nil
      end

      # { tool_name => schema } for every registered tool that declares `returns`.
      def generate
        resources = Typelizer.openapi_schemas(writer_name: :tool_outputs, openapi_version: "3.1")
                             .merge(snake_case(Typelizer.openapi_schemas(openapi_version: "3.1")))
        Registry.definitions.values.select(&:output_spec).sort_by(&:name).to_h do |defn|
          [ defn.name, Compiler.new(resources).compile(defn.output_spec) ]
        end
      end

      # Written whole and renamed into place: a test process reading the file mid-write would
      # otherwise parse half of it.
      def write!(file = FILE)
        path = Pathname(file)
        tmp = path.sub_ext(".#{Process.pid}.tmp")
        tmp.write("#{JSON.pretty_generate(generate)}\n")
        File.rename(tmp, path)
        reset!
      end

      private

      # The default writer camelizes property names for the frontend; a tool renders the same
      # resource with `snake_keys: true`.
      def snake_case(schema)
        case schema
        when Hash
          schema.to_h do |key, value|
            case key.to_s
            when "properties" then [ "properties", value.to_h { |k, v| [ k.to_s.underscore, snake_case(v) ] } ]
            when "required" then [ "required", value.map { |k| k.to_s.underscore } ]
            else [ key, snake_case(value) ]
            end
          end
        when Array then schema.map { |item| snake_case(item) }
        else schema
        end
      end
    end

    # Compiles one tool's spec. Every resource it reaches moves into the schema's own $defs: an
    # outputSchema is a standalone JSON Schema, while Typelizer writes OpenAPI component refs.
    class Compiler
      def initialize(resources)
        @resources = resources
        @defs = {}
        @names = {}
      end

      # MCP wants an outputSchema whose root says `type: object`; a root all_of says it beside allOf.
      def compile(spec)
        raise ArgumentError, "A tool returns an object: #{spec.inspect} at the root" if spec.is_a?(Array) || spec.is_a?(Nullable)

        root = spec.is_a?(String) ? rewrite(resource(spec).deep_dup) : node(spec)
        root = { "type" => "object" }.merge(root) unless root.key?("type")
        @defs.any? ? root.merge("$defs" => @defs.sort.to_h) : root
      end

      private

      def node(spec)
        case spec
        when String then { "$ref" => add_def(interface_name(spec)) }
        when Array then { "type" => "array", "items" => node(spec.first) }
        when Symbol then scalar(spec)
        when Nullable then { "anyOf" => [ node(spec.spec), { "type" => "null" } ] }
        when AllOf then { "allOf" => spec.specs.map { |part| node(part) } }
        when Enum then { "enum" => spec.values.map(&:to_s) }
        when Hash then object(spec)
        else raise ArgumentError, "Unsupported returns spec: #{spec.inspect}"
        end
      end

      def object(spec)
        props = spec.to_h { |key, value| [ key.to_s, node(value.is_a?(Optional) ? value.spec : value) ] }
        required = spec.reject { |_, value| value.is_a?(Optional) }.keys.map(&:to_s)
        { "type" => "object", "properties" => props, "required" => required }
      end

      def scalar(symbol)
        return {} if symbol == :any

        type = symbol.to_s.delete_suffix("?")
        raise ArgumentError, "Unknown returns type #{symbol.inspect}" unless SCALARS.include?(type)

        { "type" => symbol.to_s.end_with?("?") ? [ type, "null" ] : type }
      end

      def resource(name)
        @resources.fetch(interface_name(name)) do
          raise ArgumentError, "No Typelizer schema for #{name}: is it an Alba resource with Typelizer::DSL?"
        end
      end

      # Typelizer names an interface after its module too (ToolOutputsStepRun); the agent reads
      # StepRun, unless an app resource of that name is in the same schema.
      def add_def(interface)
        @names[interface] ||= begin
          short = interface.delete_prefix("ToolOutputs")
          @names.value?(short) || (short != interface && @resources.key?(short)) ? interface : short
        end
        name = @names[interface]
        unless @defs.key?(name)
          @defs[name] = {}
          @defs[name] = rewrite(resource(interface).deep_dup)
        end
        "#/$defs/#{name}"
      end

      # Typelizer writes a TypeScript-only type (`{ id: number }[]`, `Record<…>`, a jsonb column) as a
      # bare object and names a TS type it has no schema for in a $ref; both become "any value". A
      # looser schema costs a script some type help, a wrong one makes a validating client reject
      # the result.
      def rewrite(schema)
        return {} if schema.is_a?(Hash) && (opaque_object?(schema) || dangling_ref?(schema))

        case schema
        when Hash
          schema.to_h do |key, value|
            if key.to_s == "$ref" && value.to_s.start_with?(REF_PREFIX)
              [ "$ref", add_def(value.delete_prefix(REF_PREFIX)) ]
            else
              [ key.to_s, rewrite(value) ]
            end
          end
        when Array then schema.map { |item| rewrite(item) }
        when Symbol then schema.to_s
        else schema
        end
      end

      def opaque_object?(schema)
        Array(schema["type"] || schema[:type]).map(&:to_s).reject { |type| type == "null" } == [ "object" ] &&
          !(schema.key?("properties") || schema.key?(:properties))
      end

      def dangling_ref?(schema)
        ref = (schema["$ref"] || schema[:$ref]).to_s
        ref.start_with?(REF_PREFIX) && !@resources.key?(ref.delete_prefix(REF_PREFIX))
      end

      def interface_name(resource_name)
        resource_name.to_s.delete_suffix("Resource").delete("::")
      end
    end
  end
end

# frozen_string_literal: true

module Tools
  class CodeMode
    # TypeScript declarations of tools, for the agent writing a code-mode script: what `flow.<tool>`
    # takes and, where the tool declares an outputSchema, what it resolves to. A tool with no
    # schema resolves to `unknown` — the script has to look at a result before it can rely on it.
    module Declarations
      module_function

      # Wrapped in `namespace flow` because that is how a script calls them: `await flow.<name>(args)`.
      def render(definitions)
        types = {}
        functions = definitions.map { |defn| function(defn, types) }
        [ *types.sort.map { |name, body| "type #{name} = #{body};" },
          "declare namespace flow {\n#{functions.join("\n\n")}\n}" ].join("\n\n")
      end

      def function(defn, types)
        returns = defn.output_schema ? type_of(defn.output_schema, defn.output_schema, types) : "unknown"
        <<~TS.chomp
          #{doc(defn.description, '  ')}
            function #{defn.name}(args: #{args(defn.input_schema)}): Promise<#{returns}>;
        TS
      end

      def args(schema)
        props = schema["properties"] || {}
        return "{}" if props.empty?

        required = Array(schema["required"])
        lines = props.map do |name, prop|
          [ (doc(prop["description"], "    ") if prop["description"].present?),
            "    #{name}#{'?' unless required.include?(name)}: #{type_of(prop, schema, {})};" ].compact.join("\n")
        end
        "{\n#{lines.join("\n")}\n  }"
      end

      def doc(text, indent)
        lines = text.to_s.strip.split("\n")
        return "#{indent}/** #{lines.first} */" if lines.one?

        [ "#{indent}/**", *lines.map { |line| "#{indent} * #{line}".rstrip }, "#{indent} */" ].join("\n")
      end

      # `root` holds the $defs a $ref points into; every named def becomes a `type` alias once.
      def type_of(schema, root, types)
        return "unknown" unless schema.is_a?(Hash)

        if (ref = schema["$ref"])
          name = ref.split("/").last
          unless types.key?(name)
            types[name] = "unknown"
            types[name] = type_of(root.dig("$defs", name), root, types)
          end
          return name
        end
        variants = schema["oneOf"] || schema["anyOf"]
        return variants.map { |v| type_of(v, root, types) }.uniq.join(" | ") if variants
        return schema["allOf"].map { |v| type_of(v, root, types) }.join(" & ") if schema["allOf"]

        nullable = Array(schema["type"]).include?("null")
        return [ *schema["enum"].map(&:to_json), ("null" if nullable) ].compact.uniq.join(" | ") if schema["enum"]

        parts = Array(schema["type"]).map { |type| scalar(type, schema, root, types) }
        parts.empty? ? "unknown" : parts.uniq.join(" | ")
      end

      def scalar(type, schema, root, types)
        case type
        when "string", "boolean", "null" then type
        when "integer", "number" then "number"
        when "array"
          item = type_of(schema["items"], root, types)
          item.include?(" ") && !item.start_with?("{") ? "(#{item})[]" : "#{item}[]"
        when "object" then object(schema, root, types)
        else "unknown"
        end
      end

      def object(schema, root, types)
        props = schema["properties"]
        return "Record<string, unknown>" if props.blank?

        required = Array(schema["required"])
        fields = props.map { |name, prop| "#{name}#{'?' unless required.include?(name)}: #{type_of(prop, root, types)}" }
        "{ #{fields.join('; ')} }"
      end
    end
  end
end

# frozen_string_literal: true

module ModelSuggestions
  # config/model_scores.json: every model on one scale from public benchmarks, generated outside the
  # app (docs/design/model-scores.md) and committed when a vendor ships a model.
  class Scores
    PATH = Rails.root.join("config/model_scores.json")
    RUNGS = %w[simple moderate hard].freeze

    Model = Data.define(:key, :name, :vendor, :price, :level, :based_on, :categories) do
      # $ per million tokens, three parts input to one part output: an agent reads far more than it writes.
      def blended_price = price && (((3 * price.fetch("input")) + price.fetch("output")) / 4.0)

      def weak_in?(group) = categories.dig(group, "weak") == true
    end

    def self.current = @current ||= new(JSON.parse(PATH.read))

    attr_reader :sources

    def initialize(data)
      @levels = data.fetch("levels")
      @sources = data.fetch("sources")
      @models = data.fetch("models").to_h do |key, m|
        [ key, Model.new(key: key, name: m.fetch("name"), vendor: m["vendor"], price: m["price"], level: m.fetch("level"),
                         based_on: m.fetch("based_on"), categories: m.fetch("categories")) ]
      end
      @aliases = data.fetch("models").each_with_object({}) do |(key, m), map|
        Array(m["aliases"]).each { |name| map[name] = key }
      end
    end

    # The level a step of the rung needs: that of its anchor model.
    def bar(rung) = @levels.fetch(rung).fetch("level")

    def anchor(rung) = @models.fetch(@levels.fetch(rung).fetch("model"))

    # The rated model a runtime's model id names, or nil: `auto`, `default` and inference
    # profile ARNs name no model.
    def find(model_id)
      key = self.class.normalize(model_id)
      @models[key] || @models[@aliases[key]]
    end

    def model(key) = @models.fetch(key)

    # The same rule as the generator's normalize() (docs/design/workflow-model-recommendations.md
    # §3.4): runtimes report one model as claude-sonnet-5-5, us.anthropic.claude-sonnet-5-5-v1:0
    # or claude-sonnet-5-5-high.
    def self.normalize(model_id)
      id = model_id.to_s.strip.downcase
      id = id.gsub(/\s*\(auto balanced\)|\[1m\]|-preview\b/, "").strip.tr(" ", "-")
      id = id.sub(/\A(us\.|eu\.|apac\.|global\.)?(anthropic\.)?/, "").sub(/\Acursor-/, "").sub(/-v\d+(:\d+)?\z/, "")
      loop do
        shorter = id.sub(/-(minimal|low|medium|high|xhigh|max|thinking|fast|latest|\d{4}|\d{8})\z/, "")
        break if shorter == id

        id = shorter
      end
      id = id.sub(/\Aclaude-(\d)\.(\d)-([a-z]+)/, 'claude-\3-\1.\2')
      id.sub(/\A(claude-[a-z]+-\d+)-(\d+)\z/, '\1.\2')
    end
  end
end

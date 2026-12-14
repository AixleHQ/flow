# frozen_string_literal: true

module ModelSuggestions
  # What the classifier said about one step: its difficulty (the expected level, 0 simple to 2 hard)
  # and the probability that it needs each kind of work. The rung and the deciding groups follow
  # from them by the rule of docs/design/workflow-model-recommendations.md §3.3.
  Rating = Data.define(:difficulty, :needs) do
    def self.from_h(hash)
      new(difficulty: hash.fetch("difficulty").to_f, needs: hash.fetch("needs").transform_values(&:to_f))
    end

    def to_h = { "difficulty" => difficulty, "needs" => needs }

    def need(kind) = needs[kind].to_f

    def rung
      return "simple" if difficulty < 1.0
      return "hard" if difficulty >= 1.6 && (long_autonomous_coding? || need("security") >= Kinds::NEEDED)

      "moderate"
    end

    # The kinds of work rated NEEDED or more, in the classifier's order.
    def needed_kinds = Kinds::ALL.select { |kind| need(kind.id) >= Kinds::NEEDED }

    # The capability groups a model must not be weak in.
    def deciding_groups = needed_kinds.select(&:deciding).map(&:group).uniq

    private

    def long_autonomous_coding? = need("code_write") >= Kinds::NEEDED && need("autonomy") >= 0.5
  end
end

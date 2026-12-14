# frozen_string_literal: true

# The one fake of ModelSuggestions::Classifier (docs/testing.md R3), contract-tested against the
# real client in test/services/model_suggestions/classifier_test.rb. Rates a step text by the first
# rule whose pattern it matches, else as a simple step that needs nothing; a text matching a
# `fail_on` pattern fails as the real client does when Jev does not answer.
class FakeModelClassifier
  attr_reader :texts

  def initialize
    @rules = []
    @failures = []
    @texts = []
    @lock = Mutex.new
  end

  def rate_as(pattern, difficulty:, needs: {})
    @rules << [ pattern, ModelSuggestions::Rating.new(difficulty: difficulty, needs: needs.transform_keys(&:to_s)) ]
    self
  end

  def fail_on(pattern)
    @failures << pattern
    self
  end

  def rate(text)
    @lock.synchronize { @texts << text }
    raise ModelSuggestions::Classifier::Error, "the classifier answered 503" if @failures.any? { |pattern| text.match?(pattern) }

    @rules.find { |pattern, _| text.match?(pattern) }&.last || ModelSuggestions::Rating.new(difficulty: 0.2, needs: {})
  end
end

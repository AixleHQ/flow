# frozen_string_literal: true

require "test_helper"

module ModelSuggestions
  class RatingTest < ActiveSupport::TestCase
    def rating(difficulty, **needs) = Rating.new(difficulty: difficulty, needs: needs.transform_keys(&:to_s))

    test "the rung follows the difficulty, and hard needs long autonomous coding or security" do
      assert_equal "simple", rating(0.99).rung
      assert_equal "moderate", rating(1.0).rung
      assert_equal "moderate", rating(1.9).rung
      assert_equal "moderate", rating(1.5, code_write: 0.9, autonomy: 0.9).rung
      assert_equal "hard", rating(1.6, code_write: 0.7, autonomy: 0.5).rung
      assert_equal "moderate", rating(1.8, code_write: 0.7, autonomy: 0.4).rung
      assert_equal "hard", rating(1.8, security: 0.7).rung
    end

    test "only specialist kinds of work rated 0.7 or more decide, one group each" do
      subject = rating(1.2, code_write: 0.9, code_read: 0.8, tools: 0.95, docs: 0.69, writing: 0.8)

      assert_equal %w[code_write code_read tools writing], subject.needed_kinds.map(&:id)
      assert_equal %w[coding], subject.deciding_groups
    end

    test "it survives the cache's round trip" do
      subject = rating(1.3, data: 0.8)

      assert_equal subject, Rating.from_h(JSON.parse(subject.to_h.to_json))
    end
  end
end

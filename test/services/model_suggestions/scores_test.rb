# frozen_string_literal: true

require "test_helper"

module ModelSuggestions
  class ScoresTest < ActiveSupport::TestCase
    test "the committed file parses, names the three anchors and rates every model" do
      scores = Scores.current

      assert_equal %w[claude-haiku-5.5 claude-sonnet-5.5 claude-opus-5.5], Scores::RUNGS.map { |rung| scores.anchor(rung).key }
      assert_operator scores.bar("simple"), :<, scores.bar("moderate")
      assert_operator scores.bar("moderate"), :<, scores.bar("hard")
      data = JSON.parse(Scores::PATH.read)
      data["models"].each do |key, model|
        assert_kind_of Integer, model["level"], key
        assert_kind_of Hash, model["categories"], key
        model["categories"].each_value do |category|
          next unless (evidence = category["evidence"].first)

          assert data["sources"].key?(evidence["source"]), "#{key}: #{evidence['source']} has no source entry"
        end
      end
    end

    test "a runtime's id for a model finds it whatever form the runtime reports it in" do
      scores = Scores.current

      {
        "claude-sonnet-5-5" => "claude-sonnet-5.5",
        "us.anthropic.claude-sonnet-5-5-v1:0" => "claude-sonnet-5.5",
        "claude-sonnet-5-5-high" => "claude-sonnet-5.5",
        "claude-haiku-4-5-20251001" => "claude-haiku-4.5",
        "claude-4.5-haiku-thinking" => "claude-haiku-4.5",
        "sonnet" => "claude-sonnet-5.5",
        "amazon-ergo" => "ergo-1.0",
        "deepseek-v41-flash-1017-max" => "deepseek-v4.1-flash",
        "gpt-6.2-sol-high" => "gpt-6.2-sol"
      }.each { |id, key| assert_equal key, scores.find(id)&.key, id }

      %w[auto default arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/x].each do |id|
        assert_nil scores.find(id), id
      end
    end

    test "the blended price weighs input three to one" do
      model = Scores.current.find("claude-sonnet-5-5")

      assert_in_delta ((3 * model.price["input"]) + model.price["output"]) / 4.0, model.blended_price
    end
  end
end

# frozen_string_literal: true

require "test_helper"

module ModelSuggestions
  class SuggesterTest < ActiveSupport::TestCase
    # A scores file small enough to read: the rule is under test here, not the committed data.
    SCORES = {
      "levels" => { "simple" => { "model" => "small-1", "level" => 2000 },
                    "moderate" => { "model" => "mid-1", "level" => 2250 },
                    "hard" => { "model" => "big-1", "level" => 2350 } },
      "sources" => { "vals" => { "name" => "Vals AI benchmarks", "url" => "https://www.vals.ai/benchmarks" } },
      "models" => {
        "small-1" => { "name" => "Small 1", "price" => { "input" => 0.1, "output" => 0.5 }, "level" => 2000,
                       "based_on" => { "benchmarks" => 90, "sources" => 9 }, "aliases" => [ "small" ],
                       "categories" => { "docs" => { "level" => 1500, "confidence" => "high", "weak" => true,
                                                     "evidence" => [ { "benchmark" => "FACTS Multimodal", "source" => "vals",
                                                                       "place" => "24/27", "date" => "2026-12-01" } ] },
                                         "coding" => { "level" => 1900, "confidence" => "high", "weak" => false, "evidence" => [] } } },
        "mid-1" => { "name" => "Mid 1", "price" => { "input" => 2.0, "output" => 10.0 }, "level" => 2250,
                     "based_on" => { "benchmarks" => 200, "sources" => 15 }, "categories" => {} },
        "big-1" => { "name" => "Big 1", "price" => { "input" => 4.0, "output" => 20.0 }, "level" => 2350,
                     "based_on" => { "benchmarks" => 210, "sources" => 16 }, "categories" => {} },
        "big-free" => { "name" => "Big Free", "price" => nil, "level" => 2400,
                        "based_on" => { "benchmarks" => 40, "sources" => 4 }, "categories" => {} },
        "tiny-1" => { "name" => "Tiny 1", "price" => { "input" => 0.05, "output" => 0.1 }, "level" => 1800,
                      "based_on" => { "benchmarks" => 30, "sources" => 3 }, "categories" => {} }
      }
    }.freeze

    setup do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      @company = create(:company)
      @user = create(:user, :onboarding_completed, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project, name: "Dev pipeline")
      @classifier = FakeModelClassifier.new
        .rate_as(/Implement/, difficulty: 1.8, needs: { code_write: 0.9, autonomy: 0.8 })
        .rate_as(/Review/, difficulty: 1.2, needs: { code_read: 0.8, reason: 0.9 })
        .rate_as(/spec/, difficulty: 0.5, needs: { docs: 0.9 })
    end

    def connect(agent_type, model_ids, default_model: nil)
      credential = create(:agent_credential, user: @user, company: @company, agent_type: agent_type,
                                             metadata: { "default_model" => default_model }.compact)
      Rails.cache.write(credential.models_cache_key, model_ids.map { |id| { model_id: id, display_name: id.upcase } })
    end

    def membership = @user.company_memberships.find_by!(company: @company)

    def suggest(steps, membership: self.membership)
      Suggester.new(workflow: @workflow, project: @project, membership: membership,
                    payload: { name: "Dev pipeline", steps: steps }, classifier: @classifier,
                    scores: Scores.new(SCORES.deep_dup)).call
    end

    STEPS = [
      { id: 11, key: "11", name: "Triage", instructions: "Triage the card" },
      { id: nil, key: "new-1", name: "Implement", instructions: "Implement the change" },
      { id: 12, key: "12", name: "Review", instructions: "Review the PR" }
    ].freeze

    test "each runtime offers, per step, the cheapest of its models that reaches the step's bar" do
      connect("claude_code", %w[small-1 mid-1 mid-1-high big-1 unknown-9])
      connect("codex", %w[tiny-1 mid-1])
      membership.update!(runtime_order: %w[codex claude_code])

      result = suggest(STEPS)

      assert_equal %w[codex claude_code], result[:runtimes].pluck(:agentType)
      claude = result[:runtimes].find { |r| r[:agentType] == "claude_code" }
      assert_equal "Claude Code", claude[:label]
      assert_equal({ "11" => "small-1", "new-1" => "big-1", "12" => "mid-1" }, claude[:picks].transform_values { |p| p[:modelId] })
      assert_equal %w[mid-1 big-1], claude[:picks]["11"][:alsoFits]
      assert_equal({ "simple" => "small-1", "moderate" => "mid-1", "hard" => "big-1" },
                   claude[:ladder].transform_values { |p| p[:modelId] })
      assert_equal "mid-1", result[:modelKeys]["mid-1-high"]
      assert_nil result[:modelKeys]["unknown-9"]

      implement = result[:steps].find { |s| s[:key] == "new-1" }
      assert_equal [ "hard", %w[coding] ], [ implement[:rung], implement[:decidingGroups] ]
      assert_equal [ [ "code_write", 0.9 ], [ "autonomy", 0.8 ] ], implement[:kinds].pluck(:id, :probability)
      assert_equal({ fits: false, reason: "below", weakAt: [] }, implement[:verdicts]["mid-1"])
      assert_equal({ level: 2350, model: "big-1" }, result[:bars]["hard"])
    end

    test "a model weak at a kind of work the step needs is ruled out, with the benchmark behind it" do
      connect("claude_code", %w[small-1 mid-1])

      result = suggest([ { key: "1", name: "Read", instructions: "Read the attached spec" } ])

      pick = result[:runtimes].first[:picks]["1"]
      assert_equal "mid-1", pick[:modelId]
      assert_equal [ { modelId: "small-1", reason: "weak", weakAt: %w[docs] } ], pick[:ruledOut]
      docs = result[:models]["small-1"][:categories]["docs"]
      assert_equal [ true, "FACTS Multimodal", "24/27", "Vals AI benchmarks", "https://www.vals.ai/benchmarks" ],
                   [ docs[:weak], *docs[:evidence].values_at(:benchmark, :place, :source, :url) ]
      assert_not result[:models]["small-1"][:categories].key?("coding"), "only the groups some step needs are sent"
    end

    test "when nothing fits, the runtime's strongest model is offered as a fallback" do
      connect("grok", %w[tiny-1 small-1])

      pick = suggest([ STEPS[1] ])[:runtimes].first[:picks]["new-1"]

      assert_equal [ "small-1", true ], pick.values_at(:modelId, :fallback)
      assert_equal [ "tiny-1" ], pick[:ruledOut].pluck(:modelId)
    end

    test "a model with no price fits but is not suggested over one with a price" do
      connect("cursor_cli", %w[big-free big-1])

      pick = suggest([ STEPS[1] ])[:runtimes].first[:picks]["new-1"]

      assert_equal [ "big-1", false, %w[big-free] ], pick.values_at(:modelId, :fallback, :alsoFits)
    end

    test "a step is rated once per text: the cache answers until the text changes" do
      connect("claude_code", %w[small-1])
      suggest(STEPS)
      asked = @classifier.texts.size

      suggest(STEPS)
      assert_equal asked, @classifier.texts.size

      suggest([ STEPS[0].merge(instructions: "Triage the card and label it") ])
      assert_equal asked + 1, @classifier.texts.size
    end

    test "a step the classifier fails on is left unrated, the others are rated, and the failure is not cached" do
      connect("claude_code", %w[small-1 mid-1 big-1])
      @classifier.fail_on(/Review/)

      result = suggest(STEPS)

      assert_equal [ true, true, false ], result[:steps].pluck(:rated)
      assert_not result[:runtimes].first[:picks].key?("12")
      suggest(STEPS)
      assert_equal 2, @classifier.texts.count { |text| text.include?("Review the PR") }
    end

    test "a viewer with no runtime connected still gets the ratings" do
      result = suggest(STEPS, membership: nil)

      assert_empty result[:runtimes]
      assert_equal %w[simple hard moderate], result[:steps].pluck(:rung)
    end
  end
end

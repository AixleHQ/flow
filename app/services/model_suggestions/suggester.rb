# frozen_string_literal: true

module ModelSuggestions
  # Rates every step of the builder's unsaved workflow and, for each runtime the viewer has
  # connected, picks the cheapest of its models that is enough for each step
  # (docs/design/workflow-model-recommendations.md §3).
  #
  # The answer does not judge the steps' current models: the editor changes them as the person
  # applies suggestions, so it looks them up itself, in `modelKeys` and each step's `verdicts`.
  class Suggester
    CONCURRENCY = 4
    CACHE_TTL = 30.days
    ALSO_FITS = 3
    VARIANT = /-(minimal|low|medium|high|xhigh|max|thinking|fast)\z/

    Candidate = Data.define(:model_id, :score)

    # @param membership [CompanyMembership, nil] the viewer's, in the project's company: its
    #   runtimes, in the viewer's order, and each one's model list
    def initialize(workflow:, project:, membership:, payload:, classifier: Classifier.build, scores: Scores.current)
      @text = StepText.new(workflow: workflow, project: project, payload: payload)
      @membership = membership
      @classifier = classifier
      @scores = scores
    end

    def call
      steps = @text.steps.map { |step| { key: (step["key"].presence || step["id"]).to_s, name: step["name"].to_s, step: step } }
      ratings = rate_all(steps.map { |s| @text.for(s[:step]) })
      @needed_groups = ratings.compact.flat_map { |r| r.needed_kinds.map(&:group) }.uniq
      keys = model_keys(steps.map { |s| s[:step] })
      rated = keys.values.compact.uniq

      {
        steps: steps.zip(ratings).map { |s, rating| step_json(s, rating, rated) },
        runtimes: runtimes.map { |runtime| runtime_json(runtime, steps, ratings) },
        modelKeys: keys,
        models: (rated | Scores::RUNGS.map { |rung| @scores.anchor(rung).key }).index_with { |key| model_json(@scores.model(key)) },
        bars: Scores::RUNGS.index_with { |rung| { level: @scores.bar(rung), model: @scores.anchor(rung).key } },
        groups: Kinds::GROUP_LABELS
      }
    end

    private

    # --- Rating, from the cache or the classifier ---

    def rate_all(texts)
      by_digest = texts.index_by { |text| cache_key(text) }
      ratings = by_digest.transform_values { |text| cached(text) }
      by_digest.keys.reject { |key| ratings[key] }.each_slice(CONCURRENCY) do |slice|
        # The calls touch no database, so plain threads are safe; one failed step leaves the rest rated.
        slice.map { |key| [ key, Thread.new { classify(by_digest[key]) } ] }.each do |key, thread|
          next unless (rating = thread.value)

          ratings[key] = rating
          Rails.cache.write(key, rating.to_h, expires_in: CACHE_TTL)
        end
      end
      texts.map { |text| ratings[cache_key(text)] }
    end

    def cache_key(text) = "model_suggestions/rating/v#{Kinds::VERSION}/#{Digest::SHA256.hexdigest(text)}"

    def cached(text)
      (hash = Rails.cache.read(cache_key(text))) && Rating.from_h(hash)
    end

    def classify(text)
      @classifier.rate(text)
    rescue Classifier::Error => e
      Rails.logger.warn("[ModelSuggestions] #{e.message}")
      nil
    end

    # --- Runtimes and their models ---

    def runtimes
      @runtimes ||= agent_models.map do |entry|
        candidates = entry[:models].filter_map do |model|
          score = @scores.find(model[:model_id])
          score && Candidate.new(model_id: model[:model_id], score: score)
        end
        { agent_type: entry[:agent_type], models: entry[:models], candidates: one_per_model(candidates) }
      end
    end

    def agent_models = @agent_models ||= @membership&.agent_models_for_props || []

    # A runtime may offer one model several times (claude-sonnet-5-5-high, -medium): the plain id
    # stands for it where there is one, else the first the runtime lists.
    def one_per_model(candidates)
      candidates.group_by { |c| c.score.key }.values.map do |variants|
        variants.find { |c| !c.model_id.downcase.match?(VARIANT) } || variants.first
      end
    end

    # Every model id the editor may need to judge: the runtimes' models, their default models
    # and the ones the steps already pin.
    def model_keys(steps)
      ids = runtimes.flat_map { |r| r[:models].pluck(:model_id) } +
            agent_models.filter_map { |entry| entry[:default_model] } +
            steps.filter_map { |step| step["preferred_model"].presence }
      ids.uniq.index_with { |id| @scores.find(id)&.key }
    end

    # --- The rule ---

    def verdict(score, bar, deciding)
      return { fits: false, reason: "below", weakAt: [] } if score.level < bar

      weak = deciding.select { |group| score.weak_in?(group) }
      weak.empty? ? { fits: true, reason: nil, weakAt: [] } : { fits: false, reason: "weak", weakAt: weak }
    end

    # The cheapest that fits, the stronger on a tie. One with no price is not suggested over a priced
    # one; when nothing fits, the runtime's strongest model, marked as a fallback.
    def pick(candidates, bar, deciding)
      judged = candidates.map { |c| [ c, verdict(c.score, bar, deciding) ] }
      fitting = judged.select { |_, v| v[:fits] }.map(&:first)
      chosen = fitting.select { |c| c.score.price }.min_by { |c| [ c.score.blended_price, -c.score.level ] } ||
               fitting.max_by { |c| c.score.level }
      fallback = chosen.nil?
      chosen ||= candidates.max_by { |c| c.score.level }
      return nil unless chosen

      {
        modelId: chosen.model_id, fallback: fallback,
        alsoFits: (fitting - [ chosen ]).sort_by { |c| [ c.score.blended_price || Float::INFINITY, -c.score.level ] }
                                        .first(ALSO_FITS).map(&:model_id),
        ruledOut: judged.reject { |c, v| v[:fits] || c == chosen }.sort_by { |c, _| -c.score.level }
                        .map { |c, v| { modelId: c.model_id, reason: v[:reason], weakAt: v[:weakAt] } }
      }
    end

    # --- The answer ---

    def step_json(step, rating, rated)
      return { key: step[:key], name: step[:name], rated: false } unless rating

      deciding = rating.deciding_groups
      bar = @scores.bar(rating.rung)
      {
        key: step[:key], name: step[:name], rated: true, difficulty: rating.difficulty.round(2), rung: rating.rung,
        kinds: rating.needed_kinds.map do |k|
          { id: k.id, label: k.label, group: k.group, deciding: k.deciding, probability: rating.need(k.id).round(2) }
        end,
        decidingGroups: deciding,
        verdicts: rated.index_with { |key| verdict(@scores.model(key), bar, deciding) }
      }
    end

    def runtime_json(runtime, steps, ratings)
      candidates = runtime[:candidates]
      {
        agentType: runtime[:agent_type],
        label: AgentRuntime.all.find { |r| r.id == runtime[:agent_type] }&.label || runtime[:agent_type],
        models: runtime[:models].map { |m| { modelId: m[:model_id], displayName: m[:display_name] } },
        ladder: Scores::RUNGS.index_with { |rung| pick(candidates, @scores.bar(rung), [])&.slice(:modelId, :fallback) },
        picks: steps.zip(ratings).each_with_object({}) do |(step, rating), picks|
          next unless rating

          picks[step[:key]] = pick(candidates, @scores.bar(rating.rung), rating.deciding_groups)
        end
      }
    end

    def model_json(model)
      {
        name: model.name, vendor: model.vendor, level: model.level, price: model.price,
        blendedPrice: model.blended_price&.round(4), basedOn: model.based_on,
        categories: model.categories.slice(*@needed_groups).transform_values { |c| category_json(c) }
      }
    end

    def category_json(category)
      evidence = Array(category["evidence"]).first
      source = evidence && @scores.sources[evidence["source"]]
      {
        level: category["level"], confidence: category["confidence"], weak: category["weak"],
        evidence: evidence && { benchmark: evidence["benchmark"], place: evidence["place"], date: evidence["date"],
                                source: source&.fetch("name"), url: source&.fetch("url") }
      }
    end
  end
end

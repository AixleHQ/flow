import type { Step } from '@/types/generated';

// The answer of POST …/workflows/:id/model_suggestions (ModelSuggestions::Suggester).
// It does not judge the steps' current models: the editor changes them as suggestions are
// applied, so the window looks them up here, in `modelKeys` and each step's `verdicts`.

export type Rung = 'simple' | 'moderate' | 'hard';

export interface Verdict {
  fits: boolean;
  reason: 'below' | 'weak' | null;
  weakAt: string[];
}

export interface RatedStep {
  key: string;
  name: string;
  rated: true;
  difficulty: number;
  rung: Rung;
  /** The kinds of work rated NEEDED or more, each with the classifier's probability that the step needs it. */
  kinds: { id: string; label: string; group: string; deciding: boolean; probability: number }[];
  decidingGroups: string[];
  verdicts: Record<string, Verdict>;
}

export type SuggestionStep = RatedStep | { key: string; name: string; rated: false };

export interface ModelPick {
  modelId: string;
  /** No model of the runtime fits: this is its strongest. */
  fallback: boolean;
  alsoFits: string[];
  ruledOut: { modelId: string; reason: 'below' | 'weak'; weakAt: string[] }[];
}

export interface SuggestionRuntime {
  agentType: string;
  label: string;
  models: { modelId: string; displayName: string }[];
  ladder: Record<Rung, Pick<ModelPick, 'modelId' | 'fallback'> | null>;
  picks: Record<string, ModelPick | null>;
}

export interface BenchmarkEvidence {
  benchmark: string;
  /** "3/53": third of 53 models. */
  place: string;
  date: string;
  source: string | null;
  url: string | null;
}

export interface ScoredModel {
  name: string;
  vendor: string | null;
  level: number;
  price: { input: number; output: number } | null;
  blendedPrice: number | null;
  basedOn: { benchmarks: number; sources: number };
  categories: Record<
    string,
    {
      level: number;
      confidence: 'low' | 'medium' | 'high';
      weak: boolean;
      evidence: BenchmarkEvidence | null;
    }
  >;
}

export interface Suggestions {
  steps: SuggestionStep[];
  runtimes: SuggestionRuntime[];
  modelKeys: Record<string, string | null>;
  models: Record<string, ScoredModel>;
  bars: Record<Rung, { level: number; model: string }>;
  groups: Record<string, string>;
}

/** What the editor knows about the viewer's runtimes: each one's models and its default model. */
export interface RuntimeModels {
  agentType: string;
  models: { modelId: string; displayName: string; reasoningEffortLevels: string[] }[];
  defaultModel?: string | null;
}

export const RUNGS: Rung[] = ['simple', 'moderate', 'hard'];

export const formatPrice = (price: number | null | undefined) => (price == null ? 'no price' : `$${price.toFixed(2)}`);

/** The runtime a step runs on: the one it pins, else the viewer's first. */
export const runtimeOf = (step: Step, defaultRuntime: string | null) => step.requiredAgentRuntime ?? defaultRuntime;

/** The model a step runs on: the one it pins, else its runtime's default model, which may be unknown. */
export function currentModelOf(step: Step, defaultRuntime: string | null, runtimes: RuntimeModels[]): string | null {
  if (step.preferredModel) return step.preferredModel;
  const runtime = runtimeOf(step, defaultRuntime);
  return runtimes.find((r) => r.agentType === runtime)?.defaultModel ?? null;
}

export function modelName(data: Suggestions, modelId: string | null, runtime?: SuggestionRuntime): string {
  if (!modelId) return 'Default';
  const key = data.modelKeys[modelId];
  if (key && data.models[key]) return data.models[key].name;
  return runtime?.models.find((m) => m.modelId === modelId)?.displayName ?? modelId;
}

export function scoredModel(data: Suggestions, modelId: string | null): ScoredModel | null {
  const key = modelId ? data.modelKeys[modelId] : null;
  return key ? (data.models[key] ?? null) : null;
}

export type NowStatus = { kind: 'fits' | 'below' | 'weak' | 'unrated'; label: string };

export function nowStatus(data: Suggestions, step: RatedStep, modelId: string | null): NowStatus | null {
  if (!modelId) return null;
  const key = data.modelKeys[modelId];
  const verdict = key ? step.verdicts[key] : undefined;
  if (!verdict) return { kind: 'unrated', label: 'not rated' };
  if (verdict.fits) return { kind: 'fits', label: 'fits' };
  if (verdict.reason === 'below') return { kind: 'below', label: 'below the bar' };
  return { kind: 'weak', label: `weak at ${groupList(data, verdict.weakAt)}` };
}

export const groupList = (data: Suggestions, groups: string[]) =>
  groups.map((g) => (data.groups[g] ?? g).toLowerCase()).join(', ');

/**
 * A suggestion on the step's own runtime counts as cheaper when its price is below the current
 * model's, or when the current one has no known price to compare with.
 */
export function isCheaper(data: Suggestions, pickId: string, currentId: string | null): boolean {
  const pick = scoredModel(data, pickId);
  const current = scoredModel(data, currentId);
  if (!pick || pick.blendedPrice == null) return false;
  if (!current || current.blendedPrice == null) return true;
  return pick.blendedPrice < current.blendedPrice;
}

/** How much the suggested model's price differs from the current one's, in whole percent; null when either is unknown. */
export function priceChange(data: Suggestions, pickId: string, currentId: string | null): number | null {
  const pick = scoredModel(data, pickId)?.blendedPrice;
  const current = scoredModel(data, currentId)?.blendedPrice;
  if (pick == null || !current) return null;
  return Math.round(((pick - current) / current) * 100);
}

/** The step fields a Use sets: the runtime and model, and a reasoning level the model still offers. */
export function applyFields(
  step: Step,
  runtime: string,
  modelId: string,
  runtimes: RuntimeModels[],
): Pick<Step, 'requiredAgentRuntime' | 'preferredModel' | 'reasoningEffort'> {
  const levels = runtimes
    .find((r) => r.agentType === runtime)
    ?.models.find((m) => m.modelId === modelId)?.reasoningEffortLevels;
  const keepEffort =
    step.requiredAgentRuntime === runtime && step.reasoningEffort && levels?.includes(step.reasoningEffort);
  return {
    requiredAgentRuntime: runtime,
    preferredModel: modelId,
    reasoningEffort: keepEffort ? step.reasoningEffort : null,
  };
}

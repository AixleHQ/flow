import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import type { Step, Workflow } from '@/types/generated';
import { answerFetch } from 'test/fetchStub';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import { aggregatePayload, draftStep } from './builderDraft';
import type { Suggestions, Verdict } from './modelSuggestions';
import { ModelSuggestionsModal } from './ModelSuggestionsModal';

const URL = 'POST /api/v1/projects/7/workflows/3/model_suggestions';

const model = (name: string, level: number, blendedPrice: number | null, categories = {}) => ({
  name,
  vendor: 'anthropic',
  level,
  price: blendedPrice == null ? null : { input: blendedPrice, output: blendedPrice },
  blendedPrice,
  basedOn: { benchmarks: 241, sources: 18 },
  categories,
});

const fits: Verdict = { fits: true, reason: null, weakAt: [] };
const below: Verdict = { fits: false, reason: 'below', weakAt: [] };

const SUGGESTIONS: Suggestions = {
  steps: [
    {
      key: '1',
      name: 'Triage',
      rated: true,
      difficulty: 0.4,
      rung: 'simple',
      kinds: [{ id: 'writing', label: 'writing', group: 'writing', deciding: false }],
      decidingGroups: [],
      verdicts: { haiku: fits, sonnet: fits, sol: fits, grok: fits },
    },
    {
      key: '2',
      name: 'Review',
      rated: true,
      difficulty: 1.3,
      rung: 'moderate',
      kinds: [{ id: 'code_read', label: 'reads code', group: 'coding', deciding: true }],
      decidingGroups: ['coding'],
      verdicts: { haiku: below, sonnet: fits, sol: fits, grok: below },
    },
    { key: '3', name: 'Notify', rated: false },
  ],
  runtimes: [
    {
      agentType: 'claude_code',
      label: 'Claude Code',
      models: [
        { modelId: 'claude-haiku-5-5', displayName: 'Haiku' },
        { modelId: 'claude-sonnet-5-5', displayName: 'Sonnet' },
      ],
      ladder: {
        simple: { modelId: 'claude-haiku-5-5', fallback: false },
        moderate: { modelId: 'claude-sonnet-5-5', fallback: false },
        hard: { modelId: 'claude-sonnet-5-5', fallback: true },
      },
      picks: {
        '1': { modelId: 'claude-haiku-5-5', fallback: false, alsoFits: ['claude-sonnet-5-5'], ruledOut: [] },
        '2': {
          modelId: 'claude-sonnet-5-5',
          fallback: false,
          alsoFits: [],
          ruledOut: [{ modelId: 'claude-haiku-5-5', reason: 'below', weakAt: [] }],
        },
      },
    },
    {
      agentType: 'grok',
      label: 'Grok',
      models: [{ modelId: 'grok-4.7', displayName: 'grok-4.7' }],
      ladder: { simple: null, moderate: null, hard: null },
      picks: {
        '1': { modelId: 'grok-4.7', fallback: false, alsoFits: [], ruledOut: [] },
        '2': { modelId: 'grok-4.7', fallback: true, alsoFits: [], ruledOut: [] },
      },
    },
  ],
  modelKeys: { 'claude-haiku-5-5': 'haiku', 'claude-sonnet-5-5': 'sonnet', 'grok-4.7': 'grok' },
  models: {
    haiku: model('Claude Haiku 5.5', 1980, 0.2),
    sonnet: model('Claude Sonnet 5.5', 2239, 4, {
      coding: {
        level: 2308,
        confidence: 'high',
        weak: false,
        evidence: {
          benchmark: 'Vibe Code Bench',
          place: '3/53',
          date: '2026-12-09',
          source: 'Vals AI',
          url: 'https://www.vals.ai/benchmarks',
        },
      },
    }),
    opus: model('Claude Opus 5.5', 2342, 8),
    grok: model('Grok 4.7', 2040, 3),
  },
  bars: {
    simple: { level: 1980, model: 'haiku' },
    moderate: { level: 2239, model: 'sonnet' },
    hard: { level: 2342, model: 'opus' },
  },
  groups: { coding: 'Coding', writing: 'Writing' },
};

const step = (id: number, name: string, fields: Partial<Step> = {}): Step => ({
  ...draftStep([], name),
  id,
  position: id,
  ...fields,
});

const STEPS = [
  step(1, 'Triage', {
    requiredAgentRuntime: 'claude_code',
    preferredModel: 'claude-sonnet-5-5',
    reasoningEffort: 'high',
  }),
  step(2, 'Review', { requiredAgentRuntime: 'claude_code', preferredModel: 'claude-sonnet-5-5' }),
  step(3, 'Notify'),
];

const RUNTIMES = [
  {
    agentType: 'claude_code',
    defaultModel: 'claude-sonnet-5-5',
    models: [
      { modelId: 'claude-haiku-5-5', displayName: 'Haiku', reasoningEffortLevels: ['low'] },
      { modelId: 'claude-sonnet-5-5', displayName: 'Sonnet', reasoningEffortLevels: ['low', 'high'] },
    ],
  },
  { agentType: 'grok', models: [{ modelId: 'grok-4.7', displayName: 'grok-4.7', reasoningEffortLevels: [] }] },
];

function open(onApply = vi.fn(), steps = STEPS) {
  renderAuthedPage(
    <ModelSuggestionsModal
      opened
      onClose={vi.fn()}
      projectId={7}
      workflowId={3}
      workflowName="Dev pipeline"
      steps={steps}
      aggregate={() => aggregatePayload({ name: 'Dev pipeline' } as Workflow, steps)}
      runtimes={RUNTIMES}
      defaultRuntime="claude_code"
      onApply={onApply}
    />,
  );
  return onApply;
}

const rowOf = (name: string) => screen.findByRole('group', { name });

describe('ModelSuggestionsModal', () => {
  it('rates the steps and offers a cheaper model on the step’s own runtime', async () => {
    const fetchSpy = answerFetch({ [URL]: SUGGESTIONS });
    const onApply = open();

    expect(await screen.findByText('reads code')).toBeInTheDocument();
    expect(screen.getByText('Could not rate this step. The other steps are rated.')).toBeInTheDocument();
    expect(screen.getByRole('tab', { name: /Claude Code/ })).toHaveTextContent('1 cheaper');
    expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body)).aggregate.steps).toHaveLength(3);

    const review = await rowOf('Review');
    expect(within(review).getByText('Already on it')).toBeInTheDocument();

    const triage = await rowOf('Triage');
    await userEvent.click(within(triage).getByRole('button', { name: 'Use Claude Haiku 5.5' }));

    expect(onApply).toHaveBeenCalledWith(1, {
      requiredAgentRuntime: 'claude_code',
      preferredModel: 'claude-haiku-5-5',
      reasoningEffort: null,
    });
    expect(within(triage).getByText('Set to Claude Haiku 5.5')).toBeInTheDocument();
    expect(screen.getByText('1 step changed in the editor. Save the workflow to keep it.')).toBeInTheDocument();

    await userEvent.click(within(triage).getByRole('button', { name: 'Undo' }));
    expect(onApply).toHaveBeenLastCalledWith(1, {
      requiredAgentRuntime: 'claude_code',
      preferredModel: 'claude-sonnet-5-5',
      reasoningEffort: 'high',
    });
  });

  it('moves a step to another runtime, marking a model below the bar', async () => {
    answerFetch({ [URL]: SUGGESTIONS });
    const onApply = open();

    await userEvent.click(await screen.findByRole('tab', { name: /Grok/ }));

    const review = await rowOf('Review');
    expect(within(review).getByText('No Grok model reaches the bar; this is the strongest')).toBeInTheDocument();
    expect(within(review).getByText('Moves the step to Grok, below the bar')).toBeInTheDocument();
    await userEvent.click(within(review).getByRole('button', { name: 'Use on Grok' }));

    expect(onApply).toHaveBeenCalledWith(2, {
      requiredAgentRuntime: 'grok',
      preferredModel: 'grok-4.7',
      reasoningEffort: null,
    });
  });

  it('explains a suggestion with the bar, the benchmark behind it and what was ruled out', async () => {
    answerFetch({ [URL]: SUGGESTIONS });
    open();

    const review = await rowOf('Review');
    await userEvent.click(within(review).getByRole('button', { name: 'Why' }));

    expect(
      screen.getByText('A moderate step needs a model at level 2239 or above: the level of Claude Sonnet 5.5.'),
    ).toBeInTheDocument();
    expect(screen.getByText('Claude Sonnet 5.5 is the bar model itself.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Vibe Code Bench, 3rd of 53 · Vals AI/ })).toHaveAttribute(
      'href',
      'https://www.vals.ai/benchmarks',
    );
    expect(screen.getByText('Claude Haiku 5.5 (1980): below the bar')).toBeInTheDocument();
  });

  it('says why nothing loaded and retries', async () => {
    const fetchSpy = answerFetch({
      [URL]: () => new Response(JSON.stringify({ error: 'Not found' }), { status: 404 }),
    });
    open();

    expect(await screen.findByRole('button', { name: 'Retry' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });
});

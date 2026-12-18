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
      kinds: [{ id: 'writing', label: 'writing', group: 'writing', deciding: false, probability: 0.8 }],
      decidingGroups: [],
      verdicts: { haiku: fits, sonnet: fits, sol: fits, grok: fits },
    },
    {
      key: '2',
      name: 'Review',
      rated: true,
      difficulty: 1.3,
      rung: 'moderate',
      kinds: [{ id: 'code_read', label: 'reads code', group: 'coding', deciding: true, probability: 0.85 }],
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

const ON_HAIKU = [
  STEPS[0],
  step(2, 'Review', { requiredAgentRuntime: 'claude_code', preferredModel: 'claude-haiku-5-5' }),
  STEPS[2],
];

describe('ModelSuggestionsModal', () => {
  it('rates the steps and offers a cheaper model on the step’s own runtime', async () => {
    const fetchSpy = answerFetch({ [URL]: SUGGESTIONS });
    const onApply = open();

    const notify = await rowOf('Notify');
    expect(within(notify).getByText('Could not rate this step')).toBeInTheDocument();
    expect(screen.getByRole('tab', { name: /Claude Code/ })).toHaveTextContent('1 cheaper');
    expect(JSON.parse(String(fetchSpy.mock.calls[0][1]?.body)).aggregate.steps).toHaveLength(3);
    expect(
      screen.getByText(/Claude Haiku 5.5 for simple steps, Claude Sonnet 5.5 for moderate steps/),
    ).toBeInTheDocument();

    const review = await rowOf('Review');
    expect(within(review).getByText('already the cheapest that is enough')).toBeInTheDocument();
    expect(within(review).queryByRole('button', { name: /^Use / })).not.toBeInTheDocument();

    const triage = await rowOf('Triage');
    expect(within(triage).getByText('−95%')).toBeInTheDocument();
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

  it('offers a stronger model when the step’s model is below its bar', async () => {
    answerFetch({ [URL]: SUGGESTIONS });
    const onApply = open(vi.fn(), ON_HAIKU);

    const review = await rowOf('Review');
    expect(within(review).getByText('costs more')).toBeInTheDocument();
    expect(screen.getByText(/1 step needs a stronger one\./)).toBeInTheDocument();
    await userEvent.click(within(review).getByRole('button', { name: 'Use Claude Sonnet 5.5' }));

    expect(onApply).toHaveBeenCalledWith(2, {
      requiredAgentRuntime: 'claude_code',
      preferredModel: 'claude-sonnet-5-5',
      reasoningEffort: null,
    });
  });

  it('moves a step to another runtime, marking a model below the bar', async () => {
    answerFetch({ [URL]: SUGGESTIONS });
    const onApply = open();

    await userEvent.click(await screen.findByRole('tab', { name: /Grok/ }));

    expect(screen.getByText(/Using one moves that step to Grok\./)).toBeInTheDocument();
    const review = await rowOf('Review');
    expect(within(review).getByText('· below the bar', { exact: false })).toBeInTheDocument();
    await userEvent.click(within(review).getByRole('button', { name: 'Use on Grok' }));

    expect(onApply).toHaveBeenCalledWith(2, {
      requiredAgentRuntime: 'grok',
      preferredModel: 'grok-4.7',
      reasoningEffort: null,
    });
  });

  it('explains a suggestion: the bar, the current model, the benchmark behind it and what was ruled out', async () => {
    answerFetch({ [URL]: SUGGESTIONS });
    open(vi.fn(), ON_HAIKU);

    const review = await rowOf('Review');
    await userEvent.click(within(review).getByRole('button', { name: 'Why' }));

    expect(
      within(review).getByText(
        'A moderate step needs a model at least as good as Claude Sonnet 5.5 and not weak at coding. ' +
          'Claude Sonnet 5.5 is the cheapest Claude Code model that is. ' +
          'The step runs on Claude Haiku 5.5 now, which is below the bar.',
      ),
    ).toBeInTheDocument();
    expect(within(review).getByRole('link', { name: /Vibe Code Bench, 3rd of 53 · Vals AI/ })).toHaveAttribute(
      'href',
      'https://www.vals.ai/benchmarks',
    );
    expect(within(review).getByText('Claude Haiku 5.5 (1980): below the bar')).toBeInTheDocument();
    expect(within(review).getByText(/85% sure, decides, Claude Sonnet 5\.5 at 2308/)).toBeInTheDocument();
  });

  it('shows what the workflow needs and how sure the rating is for each step', async () => {
    answerFetch({ [URL]: SUGGESTIONS });
    open();

    const coding = await screen.findByRole('button', { name: 'Coding, 1 step, decides' });
    expect(screen.getByRole('button', { name: 'Writing, 1 step' })).toHaveAttribute('aria-pressed', 'false');
    await userEvent.click(coding);

    expect(coding).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('Coding: step 2, 85% sure')).toBeInTheDocument();
  });

  it('says why nothing loaded and retries', async () => {
    const fetchSpy = answerFetch({
      [URL]: () => new Response(JSON.stringify({ code: 'not_found', message: 'Record not found' }), { status: 404 }),
    });
    open();

    expect(await screen.findByRole('button', { name: 'Retry' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });
});

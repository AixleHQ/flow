import { describe, expect, it } from 'vitest';

import {
  firstStepId,
  nextStepId,
  stepPosition,
  TOUR_EVENTS,
  TOURS,
  type TourContext,
  type TourStep,
} from './tours';

// The tour finds its targets by `data-tour` attributes on ordinary components. A refactor that drops
// one breaks the tour without failing anything else, so every target and page a step names must exist.
const sources = import.meta.glob<string>(
  [
    '../../../pages/**/*.tsx',
    '../../ui/**/*.tsx',
    '../../components/**/*.tsx',
    '../../resources/**/*.tsx',
    '!**/*.test.tsx',
  ],
  { query: '?raw', import: 'default', eager: true },
);

const pageFile = (component: string) => `../../../pages/${component}.tsx`;

// `template-card:<namespace>/<slug>` is built from the template it marks.
const anchorPattern = (key: string) => (key.startsWith('template-card:') ? 'template-card:' : `'${key}'|"${key}"`);

const ctx = (overrides: Partial<TourContext> = {}): TourContext => ({
  projectId: 1,
  runId: 2,
  taskId: 3,
  taskNumber: 4,
  runState: 'completed',
  runFinished: true,
  runLoginAgent: null,
  hasAgent: true,
  firstProjectId: 1,
  feedbackEnabled: true,
  ...overrides,
});

describe('product tours', () => {
  const steps = Object.values(TOURS).flat();

  it.each(steps.filter((step) => step.page !== 'any'))('step $id is on a page that exists', (step) => {
    expect(Object.keys(sources)).toContain(pageFile(step.page));
  });

  it.each(steps.flatMap((step) => [step.target, step.clickTarget]).filter((key): key is string => Boolean(key)))(
    'target %s is rendered by some component',
    (key) => {
      const pattern = new RegExp(anchorPattern(key));
      expect(Object.values(sources).some((source) => pattern.test(source))).toBe(true);
    },
  );

  it('tour A tells one story from the welcome to the recap, and B goes from Projects', () => {
    expect([firstStepId('a'), firstStepId('b')]).toEqual(['a-welcome', 'b1']);

    const walk = (variant: 'a' | 'b', context: TourContext) => {
      const ids: string[] = [];
      let step: TourStep | undefined = TOURS[variant][0];
      while (step) {
        ids.push(step.id);
        const next = nextStepId(variant, step, context);
        step = TOURS[variant].find((candidate) => candidate.id === next);
      }
      return ids;
    };

    expect(walk('a', ctx())).toEqual(TOURS.a.map((step) => step.id));
    const failed = walk('a', ctx({ runState: 'failed' }));
    expect(failed.slice(failed.indexOf('a-wait'))).toEqual(['a-wait', 'a-menu', 'a-recap']);
    expect(walk('b', ctx())).toEqual(['b1', 'b2', 'b3', 'b4']);
    expect(walk('b', ctx({ firstProjectId: null }))).toEqual(['b1', 'b4']);
  });

  it('counts story steps, not highlights', () => {
    expect(stepPosition('a', 'a-welcome')).toEqual({ step: 1, total: 13 });
    expect(stepPosition('a', 'a-nav-agents')).toEqual({ step: 9, total: 13 });
    expect(stepPosition('a', 'a-recap')).toEqual({ step: 13, total: 13 });
    expect(TOURS.a.map((step) => step.chapter)).toEqual([...TOURS.a.map((step) => step.chapter)].sort((x, y) => x - y));
  });

  it('waits for the Assets tab of the reloaded board, and opens the tab itself for the picture', () => {
    const step = (id: string) => TOURS.a.find((candidate) => candidate.id === id);
    expect(step('a-assets-tab')?.targetWaitMs).toBeGreaterThan(0);
    expect(step('a-picture')?.enterEvent).toBe(TOUR_EVENTS.openAssetsTab);
  });

  it('mentions Send feedback only where feedback is on', () => {
    const menu = TOURS.a.find((step) => step.id === 'a-menu');
    const body = (feedbackEnabled: boolean) =>
      typeof menu?.body === 'function' ? menu.body(ctx({ feedbackEnabled })) : menu?.body;
    expect(body(true)).toMatch(/feedback/);
    expect(body(false)).not.toMatch(/feedback/);
  });
});

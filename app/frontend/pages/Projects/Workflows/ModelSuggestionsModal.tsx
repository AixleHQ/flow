import { Anchor, Badge, Button, Group, Modal, Skeleton, Stack, Tabs, Text, UnstyledButton } from '@mantine/core';
import { IconAlertTriangle, IconCheck, IconChevronRight } from '@tabler/icons-react';
import { type Dispatch, type SetStateAction, useCallback, useEffect, useState } from 'react';

import type { Step } from '@/types/generated';

import { ApiError, apiRequest } from 'shared/lib/apiFetch';
import { docsPagePath, profilePath } from 'shared/routes';

import { type aggregatePayload, stepKey } from './builderDraft';
import {
  applyFields,
  type BenchmarkEvidence,
  currentModelOf,
  formatPrice,
  groupList,
  isCheaper,
  type ModelPick,
  modelName,
  nowStatus,
  type RatedStep,
  RUNGS,
  type RuntimeModels,
  runtimeOf,
  scoredModel,
  type SuggestionRuntime,
  type Suggestions,
  type SuggestionStep,
} from './modelSuggestions';
import classes from './ModelSuggestionsModal.module.css';

type StepFields = Pick<Step, 'requiredAgentRuntime' | 'preferredModel' | 'reasoningEffort'>;

interface Props {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  workflowId: number;
  workflowName: string;
  /** The editor's steps, in order. */
  steps: Step[];
  /** The editor's unsaved state, as Save sends it: the window rates what the editor shows. */
  aggregate: () => ReturnType<typeof aggregatePayload>;
  runtimes: RuntimeModels[];
  defaultRuntime: string | null;
  onApply: (stepId: number, fields: StepFields) => void;
}

const METHOD_URL = `${docsPagePath(['workflows'])}#model-suggestions`;

/** The Suggest models window of the workflow builder (docs/design/workflow-model-recommendations.md §2). */
export function ModelSuggestionsModal(props: Props) {
  const { opened, onClose, projectId, workflowId, workflowName, aggregate } = props;
  const [data, setData] = useState<Suggestions | null>(null);
  const [loading, setLoading] = useState(false);
  const [failed, setFailed] = useState<string | null>(null);
  const [tab, setTab] = useState<string | null>(null);
  const [why, setWhy] = useState<string | null>(null);
  // What each Use replaced, by step key, so Undo can put it back.
  const [applied, setApplied] = useState<Record<string, { tab: string; previous: StepFields }>>({});

  const load = useCallback(async () => {
    setLoading(true);
    setFailed(null);
    try {
      const result = await apiRequest<Suggestions>(
        `/api/v1/projects/${projectId}/workflows/${workflowId}/model_suggestions`,
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ aggregate: aggregate() }),
        },
      );
      setData(result);
      setTab((current) => current ?? result.runtimes[0]?.agentType ?? null);
    } catch (error) {
      setFailed(error instanceof ApiError ? error.message : 'The suggestions could not be loaded.');
    } finally {
      setLoading(false);
    }
  }, [projectId, workflowId, aggregate]);

  useEffect(() => {
    if (!opened) return;
    setData(null);
    setTab(null);
    setWhy(null);
    setApplied({});
    void load();
    // Only on opening: the editor's later edits are the window's own Use clicks.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened]);

  const changes = Object.keys(applied).length;

  return (
    <Modal
      opened={opened}
      onClose={onClose}
      size={1200}
      title={
        <Stack gap={4}>
          <Text fw={600} size="lg">
            Model suggestions{' '}
            <Text span c="dimmed" fw={400} inherit>
              · {workflowName || 'Untitled workflow'}
            </Text>
          </Text>
          <Text size="sm" c="dimmed">
            Rated from each step&apos;s text, not from its runs. The cheapest model that is enough comes first.{' '}
            <Anchor href={METHOD_URL} target="_blank" size="sm">
              How models are rated
            </Anchor>
          </Text>
        </Stack>
      }
    >
      <StepsBlock data={data} steps={props.steps} loading={loading} onRetry={() => void load()} />
      {failed && !data ? (
        <Group py="md" gap="sm">
          <Text c="var(--app-warning-fg)">{failed}</Text>
          <Button size="compact-sm" variant="default" onClick={() => void load()}>
            Retry
          </Button>
        </Group>
      ) : (
        <RuntimeTabs
          {...props}
          data={data}
          tab={tab}
          onTab={(value) => {
            setTab(value);
            setWhy(null);
          }}
          why={why}
          onWhy={setWhy}
          applied={applied}
          setApplied={setApplied}
        />
      )}
      <div className={classes.footer}>
        <div className={classes.footerText}>
          <span style={{ color: changes > 0 ? 'var(--app-success-fg)' : 'var(--app-text-tertiary)' }}>
            {changes > 0
              ? `${changes} ${changes === 1 ? 'step' : 'steps'} changed in the editor. Save the workflow to keep ${changes === 1 ? 'it' : 'them'}.`
              : 'Use changes the step in the editor, as picking the model by hand does. Nothing is saved until you save the workflow.'}
          </span>
          <span className={classes.warning}>
            <IconAlertTriangle size={14} aria-hidden />
            <span>
              Use pins the step to this runtime and model. A pinned step runs only there: when the runtime runs out of
              quota, the step waits instead of moving to your next runtime.
            </span>
          </span>
        </div>
        <Button variant="default" onClick={onClose}>
          Close
        </Button>
      </div>
    </Modal>
  );
}

function StepsBlock({
  data,
  steps,
  loading,
  onRetry,
}: {
  data: Suggestions | null;
  steps: Step[];
  loading: boolean;
  onRetry: () => void;
}) {
  const byKey = new Map((data?.steps ?? []).map((s) => [s.key, s]));
  return (
    <div className={classes.section}>
      <Group gap="sm" mb={8} align="baseline">
        <span className={classes.label}>Steps</span>
        {loading && <span className={classes.muted}>Rating {steps.length} steps from their text…</span>}
      </Group>
      <div className={`${classes.stepsGrid} ${classes.head}`}>
        <span>#</span>
        <span>Step</span>
        <span>Difficulty</span>
        <span>Kinds of work it needs</span>
      </div>
      {steps.map((step, index) => {
        const rated = data ? byKey.get(stepKey(step.id)) : undefined;
        return (
          <div key={step.id} className={classes.stepsGrid}>
            <span className={classes.num}>{index + 1}</span>
            <span style={{ fontWeight: 500 }}>{step.name}</span>
            <span>
              {!data && <Skeleton height={18} width={64} />}
              {rated?.rated && (
                <span className={classes.pill} data-tone={rated.rung}>
                  {rated.rung}
                </span>
              )}
              {rated && !rated.rated && <span className={classes.faint}>—</span>}
            </span>
            <span>
              {!data && <Skeleton height={14} width={260} />}
              {rated?.rated && <KindChips step={rated} />}
              {rated && !rated.rated && (
                <Group gap="sm" c="var(--app-warning-fg)">
                  <span>Could not rate this step. The other steps are rated.</span>
                  <Button size="compact-xs" variant="default" onClick={onRetry} loading={loading}>
                    Retry
                  </Button>
                </Group>
              )}
            </span>
          </div>
        );
      })}
      <p className={classes.faint} style={{ margin: '10px 0 0', display: 'flex', alignItems: 'center', gap: 6 }}>
        <span className={classes.dot} aria-hidden /> can rule a model out. The other kinds of work show what the step
        does; the difficulty already covers them.
      </p>
    </div>
  );
}

function KindChips({ step }: { step: RatedStep }) {
  if (step.kinds.length === 0) return <span className={classes.faint}>None stands out</span>;
  return (
    <span className={classes.chips}>
      {step.kinds.map((kind) => (
        <span key={kind.id} className={`${classes.kind} ${kind.deciding ? classes.kindDeciding : ''}`}>
          {kind.deciding && <span className={classes.dot} aria-label="can rule a model out" />}
          {kind.label}
        </span>
      ))}
    </span>
  );
}

interface TabsProps extends Props {
  data: Suggestions | null;
  tab: string | null;
  onTab: (tab: string) => void;
  why: string | null;
  onWhy: (key: string | null) => void;
  applied: Record<string, { tab: string; previous: StepFields }>;
  setApplied: Dispatch<SetStateAction<Record<string, { tab: string; previous: StepFields }>>>;
}

function RuntimeTabs(props: TabsProps) {
  const { data, tab, onTab, steps, applied, setApplied, onApply } = props;
  if (!data) {
    return (
      <Stack gap={14} py="md">
        <Text size="sm" c="dimmed">
          Suggestions appear once the steps are rated. This takes a few seconds the first time; a step is rated again
          only when its text changes.
        </Text>
        {steps.map((step) => (
          <Skeleton key={step.id} height={44} />
        ))}
      </Stack>
    );
  }
  if (data.runtimes.length === 0) {
    return (
      <Text py="md" size="sm" c="dimmed">
        You have no runtime connected in this company. <Anchor href={profilePath()}>Connect one in your profile</Anchor>{' '}
        to see which of its models fit each step.
      </Text>
    );
  }

  const rowsOf = (runtime: SuggestionRuntime) => steps.map((step) => rowFor(props, data, runtime, step));
  const runtime = data.runtimes.find((r) => r.agentType === tab) ?? data.runtimes[0];
  const rows = rowsOf(runtime);
  const cheaper = rows.filter((row) => row.offer && row.ownRuntime);

  const use = (row: Row) => {
    if (!row.offer || !row.pick) return;
    const fields = applyFields(row.step, runtime.agentType, row.pick.modelId, props.runtimes);
    const previous = {
      requiredAgentRuntime: row.step.requiredAgentRuntime,
      preferredModel: row.step.preferredModel,
      reasoningEffort: row.step.reasoningEffort,
    };
    setApplied((current) => ({ ...current, [row.key]: { tab: runtime.agentType, previous } }));
    onApply(row.step.id, fields);
  };
  const undo = (row: Row) => {
    const entry = applied[row.key];
    if (!entry) return;
    onApply(row.step.id, entry.previous);
    setApplied((current) => {
      const next = { ...current };
      delete next[row.key];
      return next;
    });
  };

  return (
    <Tabs value={runtime.agentType} onChange={(value) => value && onTab(value)}>
      <Group justify="space-between" align="flex-end" wrap="nowrap">
        <Tabs.List aria-label="Runtimes" style={{ flexWrap: 'wrap' }}>
          {data.runtimes.map((r) => {
            const count = rowsOf(r).filter((row) => row.offer && row.ownRuntime).length;
            return (
              <Tabs.Tab
                key={r.agentType}
                value={r.agentType}
                rightSection={
                  count > 0 ? (
                    <Badge size="sm" color="green" variant="light">
                      {count} cheaper
                    </Badge>
                  ) : null
                }
              >
                {r.label}
              </Tabs.Tab>
            );
          })}
        </Tabs.List>
        <span className={classes.faint} style={{ paddingBottom: 10 }}>
          Only runtimes you have connected. <Anchor href={profilePath()}>Connect more in your profile</Anchor>
        </span>
      </Group>
      <Ladder data={data} runtime={runtime} />
      <div className={`${classes.rowGrid} ${classes.head}`}>
        <span>#</span>
        <span>Step</span>
        <span>Suggested · $ per 1M tokens</span>
        <span>Also fits</span>
        <span>Now</span>
        <span />
      </div>
      {rows.map((row, index) => (
        <SuggestionRow
          key={row.key}
          index={index}
          row={row}
          data={data}
          runtime={runtime}
          whyOpen={props.why === row.key}
          onWhy={() => props.onWhy(props.why === row.key ? null : row.key)}
          applied={applied[row.key]?.tab === runtime.agentType}
          onUse={() => use(row)}
          onUndo={() => undo(row)}
        />
      ))}
      {cheaper.length > 0 && (
        <Group justify="flex-end" pb="sm">
          <Button onClick={() => cheaper.forEach(use)}>Use all cheaper ({cheaper.length})</Button>
        </Group>
      )}
    </Tabs>
  );
}

function Ladder({ data, runtime }: { data: Suggestions; runtime: SuggestionRuntime }) {
  return (
    <div className={classes.ladder}>
      <span className={classes.faint}>{runtime.label} models by difficulty</span>
      {RUNGS.map((rung) => {
        const pick = runtime.ladder[rung];
        return (
          <span key={rung} style={{ display: 'inline-flex', alignItems: 'center', gap: 6 }}>
            <span className={classes.faint}>{rung}</span>
            <span style={{ fontWeight: 500 }}>{pick ? modelName(data, pick.modelId, runtime) : '—'}</span>
            {pick?.fallback && (
              <span className={classes.pill} data-tone="warn">
                below the bar
              </span>
            )}
          </span>
        );
      })}
      <span className={classes.faint}>· for a step with no specialist work</span>
    </div>
  );
}

interface Row {
  key: string;
  step: Step;
  rating: SuggestionStep | undefined;
  pick: ModelPick | null;
  ownRuntime: boolean;
  /** The Use button shows. */
  offer: boolean;
  idle: string | null;
  note: string | null;
  now: string;
  status: ReturnType<typeof nowStatus>;
}

function rowFor(props: TabsProps, data: Suggestions, runtime: SuggestionRuntime, step: Step): Row {
  const key = stepKey(step.id);
  const rating = data.steps.find((s) => s.key === key);
  const pick = runtime.picks[key] ?? null;
  const stepRuntime = runtimeOf(step, props.defaultRuntime);
  const ownRuntime = stepRuntime === runtime.agentType;
  const currentId = currentModelOf(step, props.defaultRuntime, props.runtimes);
  const base = { key, step, rating, pick, ownRuntime, offer: false, idle: null, note: null };
  const stepLabel = data.runtimes.find((r) => r.agentType === stepRuntime)?.label ?? stepRuntime ?? 'its runtime';

  if (!ownRuntime) {
    const now = `Runs on ${stepLabel}`;
    if (!rating?.rated || !pick) return { ...base, now, status: null };
    const note = `Moves the step to ${runtime.label}${pick.fallback ? ', below the bar' : ''}`;
    return { ...base, offer: true, note, now, status: null };
  }

  const name = modelName(data, currentId, runtime);
  const now = step.preferredModel ? name : `Default${currentId ? ` · ${name}` : ''}`;
  if (!rating?.rated || !pick) return { ...base, now, status: null };

  const status = nowStatus(data, rating, currentId);
  const pickKey = data.modelKeys[pick.modelId];
  if (currentId && pickKey && data.modelKeys[currentId] === pickKey) {
    return { ...base, idle: 'Already on it', now, status };
  }
  if (!isCheaper(data, pick.modelId, currentId)) {
    return { ...base, idle: 'Only cheaper models are offered here', now, status };
  }
  const notes = [step.requiredAgentRuntime ? null : `Also pins the step to ${runtime.label}`];
  if (pick.fallback) notes.push('below the bar');
  return { ...base, offer: true, note: notes.filter(Boolean).join(', ') || null, now, status };
}

function SuggestionRow({
  index,
  row,
  data,
  runtime,
  whyOpen,
  onWhy,
  applied,
  onUse,
  onUndo,
}: {
  index: number;
  row: Row;
  data: Suggestions;
  runtime: SuggestionRuntime;
  whyOpen: boolean;
  onWhy: () => void;
  applied: boolean;
  onUse: () => void;
  onUndo: () => void;
}) {
  const rated = row.rating?.rated ? row.rating : null;
  const pickModel = row.pick ? scoredModel(data, row.pick.modelId) : null;
  return (
    <div className={classes.row} role="group" aria-label={row.step.name}>
      <div className={classes.rowGrid}>
        <span className={classes.num}>{index + 1}</span>
        <Stack gap={4} align="flex-start">
          <span style={{ fontWeight: 500 }}>{row.step.name}</span>
          {rated && row.pick && (
            <UnstyledButton onClick={onWhy} aria-expanded={whyOpen} className={classes.muted}>
              <Group gap={4}>
                <IconChevronRight
                  size={12}
                  style={{ transform: whyOpen ? 'rotate(90deg)' : undefined, transition: 'transform 0.12s' }}
                  aria-hidden
                />
                Why
              </Group>
            </UnstyledButton>
          )}
        </Stack>
        <div>
          {!rated && (
            <>
              <div style={{ color: 'var(--app-warning-fg)', fontWeight: 500 }}>Not rated</div>
              <div className={classes.muted}>Retry the rating above</div>
            </>
          )}
          {rated && !row.pick && (
            <>
              <div style={{ color: 'var(--app-warning-fg)', fontWeight: 500 }}>No rated {runtime.label} model</div>
              <div className={classes.muted}>None of this runtime&apos;s models is in the scores file</div>
            </>
          )}
          {rated && row.pick && (
            <>
              <div className={classes.suggested}>
                <span>{modelName(data, row.pick.modelId, runtime)}</span>
                <span className={classes.mono}>{formatPrice(pickModel?.blendedPrice)}</span>
              </div>
              {row.pick.fallback && (
                <Stack gap={3} mt={4} align="flex-start">
                  <span className={classes.pill} data-tone="warn">
                    below the bar
                  </span>
                  <span className={classes.muted}>No {runtime.label} model reaches the bar; this is the strongest</span>
                </Stack>
              )}
            </>
          )}
        </div>
        <Stack gap={3} className={classes.muted}>
          {rated && row.pick && row.pick.alsoFits.length > 0
            ? row.pick.alsoFits.map((id) => (
                <span key={id}>
                  {modelName(data, id, runtime)}{' '}
                  <span className={classes.mono}>{formatPrice(scoredModel(data, id)?.blendedPrice)}</span>
                </span>
              ))
            : '—'}
        </Stack>
        <Group gap="6px 8px">
          <span style={{ color: row.ownRuntime ? undefined : 'var(--app-text-tertiary)' }}>{row.now}</span>
          {row.status && (
            <span className={classes.pill} data-tone={row.status.kind === 'fits' ? 'fits' : 'warn'}>
              {row.status.label}
            </span>
          )}
        </Group>
        <div className={classes.useCell}>
          {applied ? (
            <span className={classes.applied}>
              <IconCheck size={14} aria-hidden />
              {row.ownRuntime
                ? `Set to ${modelName(data, row.pick?.modelId ?? null, runtime)}`
                : `Moved to ${runtime.label}`}
              <UnstyledButton onClick={onUndo} className={classes.muted} style={{ textDecoration: 'underline' }}>
                Undo
              </UnstyledButton>
            </span>
          ) : row.offer && row.pick ? (
            <>
              <Button size="compact-sm" variant="light" onClick={onUse}>
                {row.ownRuntime ? `Use ${modelName(data, row.pick.modelId, runtime)}` : `Use on ${runtime.label}`}
              </Button>
              {row.note && <span className={classes.faint}>{row.note}</span>}
            </>
          ) : (
            row.idle && (
              <span className={classes.faint} style={{ paddingTop: 6 }}>
                {row.idle}
              </span>
            )
          )}
        </div>
      </div>
      {whyOpen && rated && row.pick && <WhyPanel data={data} runtime={runtime} step={rated} pick={row.pick} />}
    </div>
  );
}

function WhyPanel({
  data,
  runtime,
  step,
  pick,
}: {
  data: Suggestions;
  runtime: SuggestionRuntime;
  step: RatedStep;
  pick: ModelPick;
}) {
  const bar = data.bars[step.rung];
  const anchor = data.models[bar.model];
  const model = scoredModel(data, pick.modelId);
  const name = modelName(data, pick.modelId, runtime);
  const groups = [...new Map(step.kinds.map((k) => [k.group, k])).values()];
  const deciding = new Set(step.decidingGroups);

  let pickText = `${name} is at ${model?.level}`;
  if (pick.fallback) {
    pickText = `No ${runtime.label} model reaches it. ${name} is the strongest ${runtime.label} model, at ${model?.level}, so it is offered with a warning.`;
  } else if (data.modelKeys[pick.modelId] === bar.model) {
    pickText = `${name} is the bar model itself.`;
  } else {
    pickText += step.decidingGroups.length ? ` and is not weak at ${groupList(data, step.decidingGroups)}.` : '.';
  }

  return (
    <div className={classes.why}>
      <div className={classes.whyColumn}>
        <span className={classes.label}>The bar</span>
        <span>
          A {step.rung} step needs a model at level {bar.level} or above: the level of {anchor?.name ?? bar.model}.
        </span>
        <span className={classes.muted} style={{ fontSize: 13 }}>
          {pickText}
        </span>
        {model && (
          <span className={classes.faint}>
            Level from {model.basedOn.benchmarks} benchmarks in {model.basedOn.sources} sources.
          </span>
        )}
      </div>
      <div className={classes.whyColumn}>
        <span className={classes.label}>On what the step needs</span>
        {groups.length === 0 && (
          <span className={classes.muted} style={{ fontSize: 13 }}>
            None for this step: the bar alone decides.
          </span>
        )}
        {groups.map((kind) => {
          const category = model?.categories[kind.group];
          return (
            <Stack key={kind.group} gap={1}>
              <Group gap={6}>
                {deciding.has(kind.group) && <span className={classes.dot} aria-label="can rule a model out" />}
                <span style={{ fontWeight: 500 }}>{data.groups[kind.group] ?? kind.group}</span>
                <span className={classes.muted} style={{ fontSize: 13 }}>
                  {category ? `· level ${category.level}, ${category.confidence} confidence` : '· not rated'}
                </span>
                {category?.weak && (
                  <span className={classes.pill}>
                    {deciding.has(kind.group) ? 'weak here' : 'weak here, does not rule it out'}
                  </span>
                )}
              </Group>
              {category?.evidence && <Evidence evidence={category.evidence} />}
            </Stack>
          );
        })}
      </div>
      <div className={classes.whyColumn}>
        <span className={classes.label}>Ruled out</span>
        <RuledOut data={data} runtime={runtime} pick={pick} />
        <Anchor href={METHOD_URL} target="_blank" size="xs" mt={4}>
          How models are rated: the method, every benchmark and its source
        </Anchor>
      </div>
    </div>
  );
}

function Evidence({ evidence }: { evidence: BenchmarkEvidence }) {
  const [place, of] = evidence.place.split('/');
  const text = `${evidence.benchmark}, ${ordinal(Number(place))} of ${of}`;
  if (!evidence.url) return <span className={classes.faint}>{text}</span>;
  return (
    <Anchor href={evidence.url} target="_blank" rel="noopener noreferrer" size="xs">
      {text}
      {evidence.source ? ` · ${evidence.source}` : ''} ↗
    </Anchor>
  );
}

const SHOWN = 4;

function RuledOut({ data, runtime, pick }: { data: Suggestions; runtime: SuggestionRuntime; pick: ModelPick }) {
  const grouped = new Map<string, string[]>();
  for (const out of pick.ruledOut) {
    const reason = out.reason === 'below' ? 'below the bar' : `weak at ${groupList(data, out.weakAt)}`;
    const level = scoredModel(data, out.modelId)?.level;
    grouped.set(reason, [...(grouped.get(reason) ?? []), `${modelName(data, out.modelId, runtime)} (${level})`]);
  }
  const unrated = runtime.models.filter((m) => !data.modelKeys[m.modelId]).map((m) => m.displayName);
  if (grouped.size === 0 && unrated.length === 0) {
    return <span className={classes.muted}>Nothing: every rated model fits.</span>;
  }
  const list = (names: string[]) =>
    names.length > SHOWN ? `${names.slice(0, SHOWN).join(', ')} and ${names.length - SHOWN} more` : names.join(', ');
  return (
    <>
      {[...grouped].map(([reason, names]) => (
        <span key={reason} className={classes.muted} style={{ fontSize: 13 }}>
          {list(names)}: {reason}
        </span>
      ))}
      {unrated.length > 0 && (
        <span className={classes.muted} style={{ fontSize: 13 }}>
          {list(unrated)}: not rated
        </span>
      )}
    </>
  );
}

function ordinal(n: number): string {
  const suffix =
    n % 100 >= 11 && n % 100 <= 13 ? 'th' : (({ 1: 'st', 2: 'nd', 3: 'rd' } as Record<number, string>)[n % 10] ?? 'th');
  return `${n}${suffix}`;
}

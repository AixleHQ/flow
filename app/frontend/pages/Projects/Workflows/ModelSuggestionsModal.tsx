import { Anchor, Badge, Button, Group, Modal, Skeleton, Stack, Tabs, Text, UnstyledButton } from '@mantine/core';
import { IconCheck, IconChevronRight } from '@tabler/icons-react';
import { type Dispatch, type ReactNode, type SetStateAction, useCallback, useEffect, useState } from 'react';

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
  type NowStatus,
  nowStatus,
  priceChange,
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
  const [need, setNeed] = useState<string | null>(null);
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
    setNeed(null);
    setApplied({});
    void load();
    // Only on opening: the editor's later edits are the window's own Use clicks.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened]);

  const changes = Object.keys(applied).length;

  let body: ReactNode;
  if (data) {
    const needs = workflowNeeds(data, props.steps);
    body = (
      <>
        {needs && <WorkflowNeeds needs={needs} selected={need} onSelect={setNeed} />}
        <RuntimeTabs
          {...props}
          data={data}
          need={need}
          tab={tab}
          onTab={(value) => {
            setTab(value);
            setWhy(null);
          }}
          why={why}
          onWhy={setWhy}
          applied={applied}
          setApplied={setApplied}
          loading={loading}
          onRetry={() => void load()}
        />
      </>
    );
  } else if (failed) {
    body = (
      <Group py="md" gap="sm">
        <Text c="var(--app-warning-fg)">{failed}</Text>
        <Button size="compact-sm" variant="default" onClick={() => void load()}>
          Retry
        </Button>
      </Group>
    );
  } else {
    body = <Rating steps={props.steps} />;
  }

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
            The cheapest model that is enough for each step, judged from the step&apos;s text.{' '}
            <Anchor href={METHOD_URL} target="_blank" size="sm">
              How it works
            </Anchor>
          </Text>
        </Stack>
      }
    >
      {body}
      <div className={classes.footer}>
        <p className={classes.footerText}>
          {changes > 0 ? (
            <span style={{ color: 'var(--app-success-fg)' }}>
              {changes} {changes === 1 ? 'step' : 'steps'} changed in the editor. Save the workflow to keep{' '}
              {changes === 1 ? 'it' : 'them'}.
            </span>
          ) : (
            'Use changes the step in the editor; save the workflow to keep it.'
          )}{' '}
          A step you change is pinned to that runtime and model, so when the runtime runs out of quota it waits instead
          of moving to your next runtime.
        </p>
        <Button variant="default" onClick={onClose}>
          Done
        </Button>
      </div>
    </Modal>
  );
}

function Rating({ steps }: { steps: Step[] }) {
  return (
    <div className={classes.section}>
      <Text>Rating {steps.length} steps from their text…</Text>
      <span className={classes.faint}>
        This takes a few seconds the first time; a step is rated again only when its text changes.
      </span>
      <div className={classes.list}>
        {steps.map((step, index) => (
          <div key={step.id} className={`${classes.rowGrid} ${classes.row}`}>
            <span className={classes.num}>{index + 1}</span>
            <span className={classes.stepName}>{step.name}</span>
            <Skeleton height={14} width={180} />
            <Skeleton height={14} width={110} />
            <span />
          </div>
        ))}
      </div>
    </div>
  );
}

interface Need {
  group: string;
  name: string;
  deciding: boolean;
  steps: { number: number; probability: number }[];
}

/** The kinds of work the rated steps need, by group; null while no step is rated. */
function workflowNeeds(data: Suggestions, steps: Step[]): Need[] | null {
  const needs = new Map<string, Need>();
  let rated = 0;
  steps.forEach((step, index) => {
    const rating = data.steps.find((s) => s.key === stepKey(step.id));
    if (!rating?.rated) return;
    rated += 1;
    for (const kind of rating.kinds) {
      const need = needs.get(kind.group) ?? {
        group: kind.group,
        name: data.groups[kind.group] ?? kind.group,
        deciding: false,
        steps: [],
      };
      need.deciding ||= rating.decidingGroups.includes(kind.group);
      const entry = need.steps.find((s) => s.number === index + 1);
      if (entry) entry.probability = Math.max(entry.probability, kind.probability);
      else need.steps.push({ number: index + 1, probability: kind.probability });
      needs.set(kind.group, need);
    }
  });
  if (rated === 0) return null;
  return [...needs.values()].sort((a, b) => Number(b.deciding) - Number(a.deciding) || b.steps.length - a.steps.length);
}

const percent = (probability: number) => `${Math.round(probability * 100)}%`;

function WorkflowNeeds({
  needs,
  selected,
  onSelect,
}: {
  needs: Need[];
  selected: string | null;
  onSelect: (group: string | null) => void;
}) {
  const current = needs.find((need) => need.group === selected);
  const steps = (n: number) => `${n} ${n === 1 ? 'step' : 'steps'}`;
  return (
    <div className={classes.needs}>
      <Group justify="space-between" gap={12}>
        <span className={classes.label}>What this workflow needs</span>
        {needs.some((need) => need.deciding) && (
          <span className={classes.faint}>
            <span className={classes.dot} aria-hidden /> decides: a model weak at it is ruled out
          </span>
        )}
      </Group>
      {needs.length === 0 ? (
        <span className={classes.muted13}>
          Nothing specialist: each step&apos;s difficulty alone decides its model.
        </span>
      ) : (
        <Group gap={8}>
          {needs.map((need) => (
            <UnstyledButton
              key={need.group}
              className={classes.chip}
              aria-pressed={need.group === selected}
              aria-label={`${need.name}, ${steps(need.steps.length)}${need.deciding ? ', decides' : ''}`}
              onClick={() => onSelect(need.group === selected ? null : need.group)}
            >
              {need.deciding && <span className={classes.dot} aria-hidden />}
              {need.name}
              <span className={classes.chipCount}>{steps(need.steps.length)}</span>
            </UnstyledButton>
          ))}
          {current && (
            <span className={classes.faint}>
              {current.name}: {current.steps.map((s) => `step ${s.number}, ${percent(s.probability)} sure`).join(' · ')}
            </span>
          )}
        </Group>
      )}
    </div>
  );
}

type Applied = Record<string, { tab: string; previous: StepFields }>;

interface TabsProps extends Props {
  data: Suggestions;
  /** The workflow need picked above the tabs: its steps are marked. */
  need: string | null;
  tab: string | null;
  onTab: (tab: string) => void;
  why: string | null;
  onWhy: (key: string | null) => void;
  applied: Applied;
  setApplied: Dispatch<SetStateAction<Applied>>;
  loading: boolean;
  onRetry: () => void;
}

function RuntimeTabs(props: TabsProps) {
  const { data, tab, onTab, steps, applied, setApplied, onApply } = props;
  if (data.runtimes.length === 0) {
    return (
      <Text py="md" size="sm" c="dimmed">
        You have no runtime connected in this company. <Anchor href={profilePath()}>Connect one in your profile</Anchor>{' '}
        to see which of its models fit each step.
      </Text>
    );
  }

  const rowsOf = (runtime: SuggestionRuntime) => steps.map((step, index) => rowFor(props, runtime, step, index));
  const runtime = data.runtimes.find((r) => r.agentType === tab) ?? data.runtimes[0];
  const rows = rowsOf(runtime);
  const ladder = ladderLine(data, runtime);
  const cheaper = rows.filter((row) => row.offer === 'cheaper');
  const isApplied = (row: Row) => applied[row.key]?.tab === runtime.agentType;
  const open = rows.filter((row) => row.offer || !row.rating?.rated || isApplied(row));
  const quiet = rows.filter((row) => !open.includes(row));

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
  const renderRow = (row: Row) => (
    <SuggestionRow
      key={row.key}
      row={row}
      data={data}
      runtime={runtime}
      marked={!!props.need && !!row.rating?.rated && row.rating.kinds.some((k) => k.group === props.need)}
      whyOpen={props.why === row.key}
      onWhy={() => props.onWhy(props.why === row.key ? null : row.key)}
      applied={isApplied(row)}
      onUse={() => use(row)}
      onUndo={() => undo(row)}
      loading={props.loading}
      onRetry={props.onRetry}
    />
  );

  return (
    <Tabs value={runtime.agentType} onChange={(value) => value && onTab(value)}>
      <Group justify="space-between" align="flex-end" wrap="nowrap">
        <Tabs.List aria-label="Runtimes" style={{ flexWrap: 'wrap' }}>
          {data.runtimes.map((r) => {
            const count = rowsOf(r).filter((row) => row.offer === 'cheaper').length;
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
        <Anchor href={profilePath()} size="xs" pb={10}>
          Connect more runtimes
        </Anchor>
      </Group>

      <div className={classes.summary}>
        <Stack gap={3} style={{ flex: 1 }}>
          <Summary runtime={runtime} rows={rows} />
          {ladder && <span className={classes.faint}>{ladder}</span>}
        </Stack>
        {cheaper.length > 1 && <Button onClick={() => cheaper.forEach(use)}>Use all {cheaper.length} cheaper</Button>}
      </div>

      {open.length > 0 && (
        <>
          <div className={`${classes.rowGrid} ${classes.head}`}>
            <span>#</span>
            <span>Step</span>
            <span>Now → suggested</span>
            <span>$ per 1M tokens</span>
            <span />
          </div>
          {open.map(renderRow)}
        </>
      )}
      {quiet.length > 0 && (
        <>
          <div className={classes.groupLabel}>
            <span className={classes.label}>
              No change · {quiet.length} {quiet.length === 1 ? 'step' : 'steps'}
            </span>
          </div>
          {quiet.map(renderRow)}
        </>
      )}
    </Tabs>
  );
}

function Summary({ runtime, rows }: { runtime: SuggestionRuntime; rows: Row[] }) {
  const own = rows.filter((row) => row.ownRuntime);
  const count = (offer: Offer) => rows.filter((row) => row.offer === offer).length;
  const steps = (n: number) => `${n} ${n === 1 ? 'step' : 'steps'}`;

  if (own.length === 0) {
    const enough = rows.filter((row) => row.rating?.rated && row.pick && !row.pick.fallback).length;
    return (
      <span className={classes.lead}>
        A {runtime.label} model is enough for{' '}
        <strong>
          {enough} of {steps(rows.length)}
        </strong>
        . Using one moves that step to {runtime.label}.
      </span>
    );
  }

  const cheaper = count('cheaper');
  const stronger = count('stronger');
  const moves = count('move');
  return (
    <span className={classes.lead}>
      {cheaper > 0 ? (
        <>
          <strong>
            {cheaper} of {steps(own.length)}
          </strong>{' '}
          can use a cheaper {runtime.label} model.
        </>
      ) : (
        `No cheaper ${runtime.label} model is enough for its steps.`
      )}
      {stronger > 0 && ` ${steps(stronger)} ${stronger === 1 ? 'needs' : 'need'} a stronger one.`}
      {moves > 0 && ` ${steps(moves)} on other runtimes could move here.`}
    </span>
  );
}

function ladderLine(data: Suggestions, runtime: SuggestionRuntime): string | null {
  const groups: { label: string; rungs: string[] }[] = [];
  for (const rung of RUNGS) {
    const pick = runtime.ladder[rung];
    if (!pick) continue;
    const label = `${modelName(data, pick.modelId, runtime)}${pick.fallback ? ' (below the bar)' : ''}`;
    const last = groups[groups.length - 1];
    if (last?.label === label) last.rungs.push(rung);
    else groups.push({ label, rungs: [rung] });
  }
  if (groups.length === 0) return null;
  const parts = groups.map((group) => `${group.label} for ${andList(group.rungs)} steps`);
  return `By difficulty: ${andList(parts)}, unless a step needs more of one kind of work.`;
}

const andList = (items: string[]) =>
  items.length > 1 ? `${items.slice(0, -1).join(', ')} and ${items[items.length - 1]}` : items[0];

type Offer = 'cheaper' | 'stronger' | 'move';

interface Row {
  key: string;
  number: number;
  step: Step;
  rating: SuggestionStep | undefined;
  pick: ModelPick | null;
  ownRuntime: boolean;
  currentId: string | null;
  /** What the Use button does, when the row has one. */
  offer: Offer | null;
  /** The step's current model, or on another runtime's tab the runtime it runs on. */
  now: string;
  status: NowStatus | null;
  idle: string | null;
}

function rowFor(props: TabsProps, runtime: SuggestionRuntime, step: Step, index: number): Row {
  const { data } = props;
  const key = stepKey(step.id);
  const rating = data.steps.find((s) => s.key === key);
  const pick = runtime.picks[key] ?? null;
  const stepRuntime = runtimeOf(step, props.defaultRuntime);
  const ownRuntime = stepRuntime === runtime.agentType;
  const currentId = currentModelOf(step, props.defaultRuntime, props.runtimes);
  const base = {
    key,
    number: index + 1,
    step,
    rating,
    pick,
    ownRuntime,
    currentId,
    offer: null,
    status: null,
    idle: null,
  };

  if (!ownRuntime) {
    const now = data.runtimes.find((r) => r.agentType === stepRuntime)?.label ?? stepRuntime ?? 'Its runtime';
    if (!rating?.rated || !pick) return { ...base, now, idle: rating?.rated ? 'no rated model' : null };
    return { ...base, now, offer: 'move' };
  }

  const name = modelName(data, currentId, runtime);
  const now = step.preferredModel ? name : `Default${currentId ? ` (${name})` : ''}`;
  if (!rating?.rated) return { ...base, now };
  if (!pick) return { ...base, now, idle: 'no rated model' };

  const status = nowStatus(data, rating, currentId);
  const pickKey = data.modelKeys[pick.modelId];
  if (currentId && pickKey && data.modelKeys[currentId] === pickKey) {
    const idle = pick.fallback ? `the strongest ${runtime.label} model` : 'already the cheapest that is enough';
    return { ...base, now, status, idle };
  }
  if (isCheaper(data, pick.modelId, currentId)) return { ...base, now, status, offer: 'cheaper' };
  if (status?.kind === 'below' || status?.kind === 'weak') return { ...base, now, status, offer: 'stronger' };
  return { ...base, now, status, idle: 'no cheaper model is enough' };
}

function SuggestionRow({
  row,
  data,
  runtime,
  marked,
  whyOpen,
  onWhy,
  applied,
  onUse,
  onUndo,
  loading,
  onRetry,
}: {
  row: Row;
  data: Suggestions;
  runtime: SuggestionRuntime;
  marked: boolean;
  whyOpen: boolean;
  onWhy: () => void;
  applied: boolean;
  onUse: () => void;
  onUndo: () => void;
  loading: boolean;
  onRetry: () => void;
}) {
  const rated = row.rating?.rated ? row.rating : null;
  const quiet = !row.offer && !applied && rated;
  const pickName = row.pick ? modelName(data, row.pick.modelId, runtime) : null;
  const below = <span className={classes.warn}> · below the bar</span>;
  const showPick = row.pick && (row.offer || applied);

  return (
    <div
      className={`${classes.row} ${quiet ? classes.quiet : ''} ${marked ? classes.marked : ''}`}
      role="group"
      aria-label={row.step.name}
    >
      <div className={classes.rowGrid}>
        <span className={classes.num}>{row.number}</span>
        <Stack gap={4} align="flex-start">
          <Group gap={8} wrap="nowrap">
            <span className={classes.stepName}>{row.step.name}</span>
            {rated && <span className={classes.tag}>{rated.rung}</span>}
          </Group>
          {rated && row.pick && (
            <UnstyledButton onClick={onWhy} aria-expanded={whyOpen} className={classes.whyToggle}>
              <IconChevronRight
                size={12}
                style={{ transform: whyOpen ? 'rotate(90deg)' : undefined, transition: 'transform 0.12s' }}
                aria-hidden
              />
              Why
            </UnstyledButton>
          )}
        </Stack>

        <div>
          {!rated ? (
            <Group gap="sm" c="var(--app-warning-fg)">
              <span>Could not rate this step</span>
              <Button size="compact-xs" variant="default" onClick={onRetry} loading={loading}>
                Retry
              </Button>
            </Group>
          ) : (
            <span>
              <span className={showPick ? classes.muted13 : undefined}>{row.now}</span>
              {row.ownRuntime && row.status?.kind === 'unrated' && (
                <span className={classes.faint}> · {row.status.label}</span>
              )}
              {row.ownRuntime && (row.status?.kind === 'below' || row.status?.kind === 'weak') && (
                <span className={classes.warn}> · {row.status.label}</span>
              )}
              {showPick && (
                <>
                  <span className={classes.faint}> → </span>
                  <strong>{pickName}</strong>
                  {row.pick?.fallback && below}
                </>
              )}
            </span>
          )}
        </div>

        <div>{rated && <PriceCell row={row} data={data} runtime={runtime} />}</div>

        <div className={classes.useCell}>
          {applied ? (
            <span className={classes.applied}>
              <IconCheck size={14} aria-hidden />
              {row.ownRuntime ? `Set to ${pickName}` : `Moved to ${runtime.label}`}
              <UnstyledButton onClick={onUndo} className={classes.muted} style={{ textDecoration: 'underline' }}>
                Undo
              </UnstyledButton>
            </span>
          ) : (
            row.offer &&
            row.pick && (
              <>
                <Button size="compact-sm" variant={row.offer === 'stronger' ? 'default' : 'light'} onClick={onUse}>
                  {row.offer === 'move' ? `Use on ${runtime.label}` : `Use ${pickName}`}
                </Button>
                {row.offer !== 'move' && !row.step.requiredAgentRuntime && (
                  <span className={classes.faint}>also pins it to {runtime.label}</span>
                )}
              </>
            )
          )}
        </div>
      </div>
      {whyOpen && rated && row.pick && <WhyPanel data={data} runtime={runtime} step={rated} row={row} />}
    </div>
  );
}

function PriceCell({ row, data, runtime }: { row: Row; data: Suggestions; runtime: SuggestionRuntime }) {
  if (!row.pick) return <span className={classes.faint}>None of {runtime.label}&apos;s models is rated</span>;
  if (row.idle) return <span className={classes.faint}>{row.idle}</span>;
  const pickPrice = formatPrice(scoredModel(data, row.pick.modelId)?.blendedPrice);
  if (row.offer === 'move' || !row.ownRuntime) return <span className={classes.mono}>{pickPrice}</span>;

  const change = priceChange(data, row.pick.modelId, row.currentId);
  const currentPrice = scoredModel(data, row.currentId)?.blendedPrice;
  return (
    <span>
      <span className={classes.mono}>
        {currentPrice != null && `${formatPrice(currentPrice)} → `}
        {pickPrice}
      </span>
      {row.offer === 'stronger' ? (
        <span className={classes.more}> costs more</span>
      ) : (
        change != null && change < 0 && <span className={classes.save}> −{Math.abs(change)}%</span>
      )}
    </span>
  );
}

function WhyPanel({
  data,
  runtime,
  step,
  row,
}: {
  data: Suggestions;
  runtime: SuggestionRuntime;
  step: RatedStep;
  row: Row;
}) {
  const pick = row.pick as ModelPick;
  const bar = data.bars[step.rung];
  const anchor = data.models[bar.model]?.name ?? bar.model;
  const model = scoredModel(data, pick.modelId);
  const name = modelName(data, pick.modelId, runtime);
  const groups = [...new Map(step.kinds.map((k) => [k.group, k])).values()];
  const probability = (group: string) =>
    Math.max(...step.kinds.filter((k) => k.group === group).map((k) => k.probability));
  const deciding = new Set(step.decidingGroups);

  return (
    <div className={classes.why}>
      <p className={classes.whyLead}>{whyLead(data, runtime, step, row)}</p>
      <div className={classes.whyColumns}>
        <div className={classes.whyColumn}>
          <span className={classes.label}>What the step needs</span>
          {groups.length === 0 && (
            <span className={classes.muted13}>Nothing specialist: the difficulty alone decides.</span>
          )}
          {groups.map((kind) => {
            const category = model?.categories[kind.group];
            const decides = deciding.has(kind.group);
            const notes = [
              `${percent(probability(kind.group))} sure`,
              decides ? 'decides' : null,
              category ? `${name} at ${category.level}` : `${name} not rated`,
              category && category.confidence !== 'high' ? `${category.confidence} confidence` : null,
              category?.weak ? (decides ? 'weak here' : 'weak here, does not decide') : null,
            ].filter(Boolean);
            return (
              <Stack key={kind.group} gap={1}>
                <Group gap={6} wrap="nowrap" align="baseline">
                  {decides && <span className={classes.dot} aria-label="decides" />}
                  <span style={{ fontWeight: 500 }}>{data.groups[kind.group] ?? kind.group}</span>
                  <span className={classes.muted13}>· {notes.join(', ')}</span>
                </Group>
                {category?.evidence && <Evidence evidence={category.evidence} />}
              </Stack>
            );
          })}
        </div>
        <div className={classes.whyColumn}>
          <span className={classes.label}>Other {runtime.label} models</span>
          <OtherModels data={data} runtime={runtime} pick={pick} />
          {model && (
            <span className={classes.faint}>
              Bar {bar.level}, the level of {anchor}; {name} at {model.level}, from {model.basedOn.benchmarks}{' '}
              benchmarks in {model.basedOn.sources} sources.
            </span>
          )}
          <Anchor href={METHOD_URL} target="_blank" size="xs">
            How models are rated, with every benchmark
          </Anchor>
        </div>
      </div>
    </div>
  );
}

function whyLead(data: Suggestions, runtime: SuggestionRuntime, step: RatedStep, row: Row): string {
  const pick = row.pick as ModelPick;
  const anchor = data.models[data.bars[step.rung].model]?.name ?? data.bars[step.rung].model;
  const name = modelName(data, pick.modelId, runtime);
  const pickPrice = scoredModel(data, pick.modelId)?.blendedPrice ?? Infinity;

  let lead: string;
  if (pick.fallback) {
    lead = `No ${runtime.label} model reaches the bar of a ${step.rung} step, the level of ${anchor}. ${name} is the strongest, so it is suggested, marked below the bar.`;
  } else {
    const weakCheaper = pick.ruledOut
      .filter((out) => out.reason === 'weak')
      .map((out) => ({ out, price: scoredModel(data, out.modelId)?.blendedPrice ?? Infinity }))
      .filter(({ price }) => price < pickPrice)
      .sort((a, b) => a.price - b.price)[0]?.out;
    if (weakCheaper) {
      lead = `${modelName(data, weakCheaper.modelId, runtime)} would be enough for a ${step.rung} step, but it is weak at ${groupList(data, weakCheaper.weakAt)}, which this step needs. ${name} is the cheapest ${runtime.label} model that is not.`;
    } else {
      const needs = step.decidingGroups.length ? ` and not weak at ${groupList(data, step.decidingGroups)}` : '';
      lead = `A ${step.rung} step needs a model at least as good as ${anchor}${needs}. ${name} is the cheapest ${runtime.label} model that is.`;
    }
  }
  if (row.offer === 'stronger' && row.status) {
    lead += ` The step runs on ${row.now} now, which is ${row.status.label}.`;
  }
  return lead;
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

function OtherModels({ data, runtime, pick }: { data: Suggestions; runtime: SuggestionRuntime; pick: ModelPick }) {
  const list = (names: string[]) =>
    names.length > SHOWN ? `${names.slice(0, SHOWN).join(', ')} and ${names.length - SHOWN} more` : names.join(', ');
  const grouped = new Map<string, string[]>();
  for (const out of pick.ruledOut) {
    const reason = out.reason === 'below' ? 'below the bar' : `weak at ${groupList(data, out.weakAt)}`;
    const level = scoredModel(data, out.modelId)?.level;
    const label = `${modelName(data, out.modelId, runtime)}${level ? ` (${level})` : ''}`;
    grouped.set(reason, [...(grouped.get(reason) ?? []), label]);
  }
  const unrated = runtime.models.filter((m) => !data.modelKeys[m.modelId]).map((m) => m.displayName);

  if (pick.alsoFits.length === 0 && grouped.size === 0 && unrated.length === 0) {
    return <span className={classes.muted13}>None: it is the only one.</span>;
  }
  return (
    <>
      {pick.alsoFits.length > 0 && (
        <span className={classes.muted13}>
          Also enough:{' '}
          {pick.alsoFits
            .map((id) => `${modelName(data, id, runtime)} ${formatPrice(scoredModel(data, id)?.blendedPrice)}`)
            .join(', ')}
        </span>
      )}
      {[...grouped].map(([reason, names]) => (
        <span key={reason} className={classes.muted13}>
          {list(names)}: {reason}
        </span>
      ))}
      {unrated.length > 0 && <span className={classes.muted13}>{list(unrated)}: not rated</span>}
    </>
  );
}

function ordinal(n: number): string {
  const suffix =
    n % 100 >= 11 && n % 100 <= 13 ? 'th' : (({ 1: 'st', 2: 'nd', 3: 'rd' } as Record<number, string>)[n % 10] ?? 'th');
  return `${n}${suffix}`;
}

import { Collapse, Loader, Text, UnstyledButton } from '@mantine/core';
import {
  IconAlertTriangle,
  IconBulb,
  IconChevronDown,
  IconChevronRight,
  IconCircle,
  IconCircleCheckFilled,
  IconCircleDot,
  IconFileText,
  IconPencil,
  IconPlug,
  IconSearch,
  IconTerminal2,
  IconUsers,
  IconWorld,
} from '@tabler/icons-react';
import { type ReactNode, useState } from 'react';

import {
  type Block,
  diffStat,
  duration,
  exploreLabel,
  fileName,
  hasFailed,
  isRunning,
  type PlanEntry,
  type Step,
  type ToolEntry,
  type ToolKind,
  toolLabel,
  workSummary,
} from './chatModel';
import classes from './SessionChat.module.css';

const KIND_ICONS: Record<ToolKind, typeof IconTerminal2> = {
  command: IconTerminal2,
  write: IconPencil,
  read: IconFileText,
  search: IconSearch,
  web: IconWorld,
  agent: IconUsers,
  other: IconPlug,
};

const VISIBLE_STEPS = 8;

function DiffView({ diff, path }: { diff: string; path: string | null }) {
  return (
    <div className={classes.diff}>
      {path && <div className={classes.diffPath}>{path}</div>}
      <pre className={classes.diffBody}>
        {diff.split('\n').map((line, i) => {
          const sign = line.charAt(0);
          const cls = sign === '+' ? classes.added : sign === '-' ? classes.removed : undefined;
          return (
            <span key={i} className={cls}>
              <span className={classes.sign} aria-hidden>
                {sign === '+' || sign === '-' ? sign : ' '}
              </span>
              {line.slice(sign === '+' || sign === '-' ? 1 : 0)}
              {'\n'}
            </span>
          );
        })}
      </pre>
    </div>
  );
}

function TerminalView({ command, output }: { command: string | null; output: string | null }) {
  return (
    <pre className={classes.terminal}>
      {command && (
        <span className={classes.command}>
          <span className={classes.prompt} aria-hidden>
            ${' '}
          </span>
          {command}
          {'\n'}
        </span>
      )}
      {output && <span className={classes.output}>{output}</span>}
    </pre>
  );
}

function ToolDetails({ tool }: { tool: ToolEntry }) {
  if (tool.kind === 'write' && tool.diff) return <DiffView diff={tool.diff} path={tool.summary} />;
  if (tool.kind === 'command') return <TerminalView command={tool.detail} output={tool.output} />;
  return (
    <>
      {tool.detail && <pre className={classes.plain}>{tool.detail}</pre>}
      {tool.output && <pre className={classes.plain}>{tool.output}</pre>}
    </>
  );
}

const hasDetails = (tool: ToolEntry) => !!(tool.detail || tool.output || tool.diff);

function StatusMark({ status }: { status: ToolEntry['status'] }) {
  if (status === 'running') {
    return <Loader size={10} color="var(--app-text-tertiary)" role="img" aria-label="Running" />;
  }
  if (status === 'failed') {
    return <IconAlertTriangle size={13} color="var(--app-danger-fg)" role="img" aria-label="Did not work" />;
  }
  return null;
}

function StepRow({
  icon,
  label,
  extra,
  open,
  onToggle,
  children,
}: {
  icon: ReactNode;
  label: ReactNode;
  extra?: ReactNode;
  open: boolean;
  onToggle: (() => void) | null;
  children?: ReactNode;
}) {
  return (
    <li className={classes.step}>
      <UnstyledButton
        className={classes.stepHead}
        onClick={onToggle ?? undefined}
        disabled={!onToggle}
        aria-expanded={onToggle ? open : undefined}
      >
        <span className={classes.stepIcon}>{icon}</span>
        <span className={classes.stepLabel}>{label}</span>
        {extra}
        {onToggle && <IconChevronRight size={13} className={open ? classes.caretOpen : classes.caret} aria-hidden />}
      </UnstyledButton>
      {children && <Collapse expanded={open}>{children}</Collapse>}
    </li>
  );
}

function ToolStep({ tool }: { tool: ToolEntry }) {
  const [open, setOpen] = useState(false);
  const Icon = KIND_ICONS[tool.kind];
  const rawCommand = tool.kind === 'command' && (!tool.summary || tool.summary === tool.detail);
  const stat = tool.kind === 'write' ? diffStat(tool.diff) : null;

  return (
    <StepRow
      icon={<Icon size={14} />}
      label={rawCommand ? <code className={classes.inlineCode}>{tool.detail ?? tool.name}</code> : toolLabel(tool)}
      extra={
        <>
          {stat && (stat.added > 0 || stat.removed > 0) && (
            <span className={classes.stat}>
              <span className={classes.statAdded}>+{stat.added}</span>
              <span className={classes.statRemoved}>−{stat.removed}</span>
            </span>
          )}
          <StatusMark status={tool.status} />
        </>
      }
      open={open}
      onToggle={hasDetails(tool) ? () => setOpen((o) => !o) : null}
    >
      <div className={classes.stepBody}>
        <ToolDetails tool={tool} />
      </div>
    </StepRow>
  );
}

/**
 * Consecutive reads and searches. The row stays the same element as more arrive, so a
 * detail the person opened on the first read stays open.
 */
function ExploreStep({ step }: { step: Extract<Step, { kind: 'explore' }> }) {
  const [open, setOpen] = useState(false);
  const { tools } = step;
  const single = tools.length === 1 ? tools[0] : null;
  const names = [...new Set(tools.map((t) => fileName(t.summary)).filter(Boolean))];
  const Icon = single ? KIND_ICONS[single.kind] : IconSearch;

  return (
    <StepRow
      icon={<Icon size={14} />}
      label={
        <>
          {exploreLabel(tools)}
          {!single && (
            <span className={classes.fileHint}>
              {names.slice(0, 3).join(', ')}
              {names.length > 3 && `, +${names.length - 3}`}
            </span>
          )}
        </>
      }
      extra={<StatusMark status={isRunning(step) ? 'running' : hasFailed(step) ? 'failed' : 'done'} />}
      open={open}
      onToggle={single && !hasDetails(single) ? null : () => setOpen((o) => !o)}
    >
      {single ? (
        <div className={classes.stepBody}>
          <ToolDetails tool={single} />
        </div>
      ) : (
        <ul className={classes.substeps}>
          {tools.map((tool) => (
            <ToolStep key={tool.id} tool={tool} />
          ))}
        </ul>
      )}
    </StepRow>
  );
}

function ThinkingStep({ text }: { text: string }) {
  const [open, setOpen] = useState(false);
  return (
    <StepRow
      icon={<IconBulb size={14} />}
      label={<span className={classes.thought}>Thought it over</span>}
      open={open}
      onToggle={() => setOpen((o) => !o)}
    >
      <div className={classes.stepBody}>
        <Text size="sm" c="var(--app-text-secondary)" className={classes.thoughtText}>
          {text}
        </Text>
      </div>
    </StepRow>
  );
}

function StepItem({ step }: { step: Step }) {
  if (step.kind === 'thinking') return <ThinkingStep text={step.entry.text} />;
  if (step.kind === 'explore') return <ExploreStep step={step} />;
  return <ToolStep tool={step.tool} />;
}

/**
 * One stretch of the agent's work. A finished stretch of more than a few steps folds
 * under what it came to; the one in progress stays open, so the person sees it move.
 */
export function WorkBlock({ block, active }: { block: Extract<Block, { kind: 'work' }>; active: boolean }) {
  const foldable = !active && block.steps.length > 3;
  const [toggled, setToggled] = useState<boolean | null>(null);
  const open = toggled ?? !foldable;
  const [showAll, setShowAll] = useState(false);
  const hidden = showAll ? 0 : Math.max(0, block.steps.length - VISIBLE_STEPS);
  const steps = block.steps.slice(hidden);
  const took = duration(block.startedAt, block.endedAt);
  const failed = block.steps.filter(hasFailed).length;

  const list = (
    <ul className={foldable ? `${classes.steps} ${classes.foldedSteps}` : classes.steps}>
      {hidden > 0 && (
        <li>
          <UnstyledButton className={classes.earlier} onClick={() => setShowAll(true)}>
            Show {hidden} earlier {hidden === 1 ? 'step' : 'steps'}
          </UnstyledButton>
        </li>
      )}
      {steps.map((step) => (
        <StepItem key={step.id} step={step} />
      ))}
      {active && !block.steps.some(isRunning) && <WorkingRow />}
    </ul>
  );

  if (!foldable) return <div className={classes.work}>{list}</div>;

  return (
    <div className={classes.work}>
      <UnstyledButton className={classes.workHead} onClick={() => setToggled(!open)} aria-expanded={open}>
        <span className={classes.workTitle}>{took ? `Worked for ${took}` : 'Worked'}</span>
        <span className={classes.workSummary}>
          {workSummary(block.steps)}
          {failed > 0 && <span className={classes.workFailed}>, {failed} did not work</span>}
        </span>
        <IconChevronDown size={13} className={open ? classes.foldOpen : classes.fold} aria-hidden />
      </UnstyledButton>
      <Collapse expanded={open}>{list}</Collapse>
    </div>
  );
}

export function WorkingRow() {
  return (
    <li className={classes.working}>
      <span className={classes.pulse} aria-hidden />
      <span className={classes.shimmer}>Working</span>
    </li>
  );
}

export function PlanCard({ entry }: { entry: PlanEntry }) {
  const done = entry.items.filter((i) => i.status === 'completed').length;
  return (
    <section className={classes.plan} aria-label="Plan">
      <header className={classes.planHead}>
        <Text size="sm" fw={600} span>
          Plan
        </Text>
        <Text size="xs" span c="var(--app-text-tertiary)">
          {done} of {entry.items.length} done
        </Text>
      </header>
      <div className={classes.planBar}>
        <div style={{ width: `${entry.items.length ? (done / entry.items.length) * 100 : 0}%` }} />
      </div>
      <ul className={classes.planItems}>
        {entry.items.map((item, i) => (
          <li key={i} data-status={item.status}>
            {item.status === 'completed' ? (
              <IconCircleCheckFilled size={15} className={classes.planDoneIcon} role="img" aria-label="Done" />
            ) : item.status === 'in_progress' ? (
              <IconCircleDot size={15} className={classes.planNowIcon} role="img" aria-label="In progress" />
            ) : (
              <IconCircle size={15} className={classes.planTodoIcon} role="img" aria-label="To do" />
            )}
            <span>{item.text}</span>
          </li>
        ))}
      </ul>
    </section>
  );
}

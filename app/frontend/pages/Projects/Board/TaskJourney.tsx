import { Link } from '@inertiajs/react';
import { Anchor, VisuallyHidden } from '@mantine/core';
import { IconArrowUp } from '@tabler/icons-react';

import { formatUiDateTime, formatUiDay } from 'shared/lib/formatDate';
import { companyProjectWorkflowRunPath } from 'shared/routes';

import { boardNames } from './columnGroups';
import styles from './TaskJourney.module.css';
import type { JourneyStep } from './types';

const DELETED_COLUMN = 'Deleted column';

function actorLabel(step: JourneyStep): string {
  if (step.actorName) return step.actorName;
  if (step.actorType === 'gate') return 'A gate';
  return step.actorType === 'human' ? 'Someone' : 'Automation';
}

function MovedBy({ projectId, step }: { projectId: number; step: JourneyStep }) {
  const run = step.workflowRun;
  return (
    <div className={styles.by}>
      <IconArrowUp size={11} aria-hidden />
      <VisuallyHidden>Moved by </VisuallyHidden>
      {run ? (
        <Anchor
          component={Link}
          href={companyProjectWorkflowRunPath(projectId, run.id)}
          size="xs"
          underline="always"
          c="var(--app-primary-strong)"
        >
          {run.workflowName ?? 'Workflow run'}
        </Anchor>
      ) : (
        <span className={styles.actor}>{actorLabel(step)}</span>
      )}
    </div>
  );
}

/**
 * The columns a task went through, newest on top, down to the column it was created in. Between two
 * steps sits who moved it: a workflow run, linked, or a person.
 */
export function TaskJourney({
  projectId,
  steps,
  showBoards,
}: {
  projectId: number;
  steps: JourneyStep[];
  /** The boards that hold each column; only while the project has several. */
  showBoards: boolean;
}) {
  return (
    <ol className={styles.journey} aria-label="Journey">
      {steps.map((step, index) => {
        const current = index === 0;
        return (
          <li
            key={`${step.at}-${index}`}
            className={current ? `${styles.step} ${styles.current}` : styles.step}
            aria-current={current ? 'step' : undefined}
          >
            <span className={styles.dot} aria-hidden />
            <div className={styles.box}>
              <div className={styles.top}>
                <span className={step.column ? styles.column : `${styles.column} ${styles.deleted}`}>
                  {step.column?.name ?? DELETED_COLUMN}
                </span>
                <time className={styles.meta} dateTime={step.at} title={formatUiDateTime(step.at)}>
                  {formatUiDay(step.at)}
                </time>
              </div>
              {showBoards && step.column && <div className={styles.boards}>{boardNames(step.column.boards)}</div>}
            </div>
            {!step.created && <MovedBy projectId={projectId} step={step} />}
          </li>
        );
      })}
    </ol>
  );
}

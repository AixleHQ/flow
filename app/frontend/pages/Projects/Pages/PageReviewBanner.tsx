import { Link, router } from '@inertiajs/react';
import { ActionIcon, Anchor, Button, Group, Popover, Spoiler, Stack, Text } from '@mantine/core';
import { IconInfoCircle } from '@tabler/icons-react';

import type { PageReview } from '@/types/generated';

import { formatDateMedium } from 'shared/lib/formatDate';
import { ReviewNote } from 'shared/resources/reviews/ReviewNote';
import { REVIEW_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import {
  companyProjectBoardPath,
  companyProjectSessionPath,
  companyProjectWorkflowRunPath,
  reopenCompanyProjectReviewPath,
} from 'shared/routes';

import { TextButton } from './PageNote';
import classes from './PageScreen.module.css';
import { closedLine, holdsTask, isAtWork, type ReviewWork } from './reviewOutcome';

export function ReviewDetails({
  projectId,
  review,
  canReopen,
}: {
  projectId: number;
  review: PageReview;
  canReopen: boolean;
}) {
  const isOpen = review.state === 'open';
  const meta = [
    review.mode === 'gated' ? 'Opened by an automatic step' : 'Opened by an interactive session',
    review.requestedByName && `asked by ${review.requestedByName}`,
    isOpen && (review.mode === 'gated' ? 'any member decides' : 'any reviewer decides'),
    formatDateMedium(review.createdAt),
  ].filter(Boolean);

  return (
    <Popover position="bottom-end" width={320} shadow="md" withArrow>
      <Popover.Target>
        <ActionIcon variant="subtle" color="gray" size="sm" aria-label="Review details">
          <IconInfoCircle size={16} />
        </ActionIcon>
      </Popover.Target>
      <Popover.Dropdown>
        <Stack gap={6}>
          <Text size="sm">{meta.join(' · ')}</Text>
          {review.workflowRunId !== null && (
            <Anchor component={Link} href={companyProjectWorkflowRunPath(projectId, review.workflowRunId)} size="sm">
              Run #{review.workflowRunId}
              {review.stepName ? ` · step ${review.stepName}` : ''}
            </Anchor>
          )}
          {review.boardTaskNumber !== null && (
            <Anchor component={Link} href={companyProjectBoardPath(projectId, { n: review.boardTaskNumber })} size="sm">
              Task #{review.boardTaskNumber}
              {review.boardTaskTitle ? ` ${review.boardTaskTitle}` : ''}
            </Anchor>
          )}
          {!isOpen && review.note && <ReviewNote source={review.note} />}
          {!isOpen && canReopen && (
            <TextButton onClick={() => router.post(reopenCompanyProjectReviewPath(projectId, review.id))}>
              Open the review again
            </TextButton>
          )}
        </Stack>
      </Popover.Dropdown>
    </Popover>
  );
}

export function PageReviewBanner({
  projectId,
  review,
  work,
  canExecute,
  empty,
  onFinish,
}: {
  projectId: number;
  review: PageReview;
  work: ReviewWork | null;
  canExecute: boolean;
  /** The member has no notes yet. */
  empty: boolean;
  onFinish: () => void;
}) {
  if (review.state === 'open') {
    return (
      <section className={classes.banner} aria-label="Review">
        <Group justify="space-between" wrap="nowrap" gap="xs">
          <Group gap={8} wrap="nowrap">
            <span className={classes.dot} data-tone="ask" />
            <Text size="sm" fw={600}>
              The agent asks for a review
            </Text>
          </Group>
          <ReviewDetails projectId={projectId} review={review} canReopen={false} />
        </Group>
        {review.note && (
          <Spoiler maxHeight={180} showLabel="Show all" hideLabel="Show less">
            <ReviewNote source={review.note} />
          </Spoiler>
        )}
        <Text size="xs" c="dimmed">
          Version {review.pageVersion}
          {holdsTask(review) && (
            <>
              {' · holds '}
              <Anchor
                component={Link}
                href={companyProjectBoardPath(projectId, { n: review.boardTaskNumber })}
                title={review.boardTaskTitle ?? undefined}
                inherit
              >
                task #{review.boardTaskNumber}
              </Anchor>
            </>
          )}
        </Text>
        {canExecute && empty && (
          <Group gap={6}>
            <Text size="xs" c="dimmed">
              Nothing to add?
            </Text>
            <TextButton onClick={onFinish}>Finish without notes</TextButton>
          </Group>
        )}
      </section>
    );
  }

  if (!work) return null;
  const changes = review.verdict === 'changes_requested';
  let tone = changes ? 'ask' : 'done';
  if (isAtWork(work)) tone = 'work';
  const task =
    review.boardTaskNumber !== null && work.taskColumn && `task #${review.boardTaskNumber}: ${work.taskColumn}`;

  return (
    <section className={classes.banner} aria-label="Review">
      <Group justify="space-between" wrap="nowrap" gap="xs">
        <Group gap={8} wrap="nowrap">
          <span className={classes.dot} data-tone={tone} />
          <Text size="sm" fw={600}>
            {changes && isAtWork(work)
              ? `The agent is working on version ${review.pageVersion + 1}`
              : ((review.verdict && REVIEW_VERDICTS[review.verdict]?.label) ?? 'The review is closed')}
          </Text>
        </Group>
        <ReviewDetails projectId={projectId} review={review} canReopen={false} />
      </Group>
      <Text size="xs" c="dimmed">
        {[closedLine(review), task].filter(Boolean).join(' · ')}
      </Text>
      <Group gap="xs">
        {work.runId !== null && (
          <Button
            component={Link}
            href={companyProjectWorkflowRunPath(projectId, work.runId)}
            variant="default"
            size="xs"
          >
            Watch the run
          </Button>
        )}
        {work.runId === null && work.sessionId !== null && (
          <Button
            component={Link}
            href={companyProjectSessionPath(projectId, work.sessionId)}
            variant="default"
            size="xs"
          >
            Watch the session
          </Button>
        )}
        {canExecute && (
          <Button
            variant="default"
            size="xs"
            onClick={() => router.post(reopenCompanyProjectReviewPath(projectId, review.id))}
          >
            Open the review again
          </Button>
        )}
      </Group>
    </section>
  );
}

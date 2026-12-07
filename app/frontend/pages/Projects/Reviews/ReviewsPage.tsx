import { Head, Link, usePage } from '@inertiajs/react';
import { Anchor, Badge, Box, Group, Paper, Stack, Switch, Tabs, Text } from '@mantine/core';
import { IconClipboardCheck } from '@tabler/icons-react';
import { useState } from 'react';

import type { PageReview, Project } from '@/types/generated';

import { formatDateMedium } from 'shared/lib/formatDate';
import { plural, REVIEW_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import { companyProjectReviewPath, companyProjectSessionPath } from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

type ReviewRow = PageReview & { reviewedByMe: boolean };

interface Props extends SharedProps {
  project: Project;
  reviews: ReviewRow[];
}

function groupBySession(reviews: ReviewRow[]) {
  const groups = new Map<number | null, ReviewRow[]>();
  for (const review of reviews) {
    const rows = groups.get(review.sessionId) ?? [];
    rows.push(review);
    groups.set(review.sessionId, rows);
  }
  return [...groups.entries()];
}

function ReviewItem({ projectId, review }: { projectId: number; review: ReviewRow }) {
  const verdict = review.verdict ? REVIEW_VERDICTS[review.verdict] : null;
  const meta = [
    review.stepName,
    review.boardTaskNumber !== null &&
      `Task #${review.boardTaskNumber}${review.boardTaskTitle ? ` ${review.boardTaskTitle}` : ''}`,
    review.requestedByName && `Opened by ${review.requestedByName}`,
    formatDateMedium(review.createdAt),
  ].filter(Boolean);

  return (
    <Group
      role="listitem"
      justify="space-between"
      wrap="nowrap"
      gap="md"
      py="sm"
      px="md"
      style={{ borderTop: '1px solid var(--app-border-subtle)' }}
    >
      <Stack gap={2} style={{ minWidth: 0 }}>
        <Group gap="xs" wrap="wrap">
          <Anchor component={Link} href={companyProjectReviewPath(projectId, review.id)} fw={600} size="sm">
            {review.pageTitle}
          </Anchor>
          <Text size="xs" c="dimmed">
            v{review.pageVersion}
          </Text>
          {review.reviewedByMe && (
            <Badge size="xs" variant="light" color="gray" tt="none">
              You reviewed it
            </Badge>
          )}
        </Group>
        <Text size="xs" c="dimmed" truncate>
          {meta.join(' · ')}
        </Text>
      </Stack>
      <Group gap="xs" wrap="nowrap" style={{ flexShrink: 0 }}>
        <Text size="xs" c="dimmed">
          {review.submissionsCount === 0 ? 'No feedback yet' : plural(review.submissionsCount, 'response')}
        </Text>
        {review.state === 'open' && review.gated && review.boardTaskNumber !== null && (
          <Badge variant="outline" color="orange" tt="none">
            Holds task #{review.boardTaskNumber}
          </Badge>
        )}
        {review.state !== 'open' && verdict && <StatusBadge tone={verdict.tone}>{verdict.label}</StatusBadge>}
        {review.state !== 'open' && !verdict && <StatusBadge state="completed" />}
      </Group>
    </Group>
  );
}

const ReviewsPage = () => {
  const { project, reviews } = usePage<Props>().props;
  const [tab, setTab] = useState<string | null>('open');
  const [notReviewedByMe, setNotReviewedByMe] = useState(false);

  const open = reviews.filter((review) => review.state === 'open');
  const completed = reviews.filter((review) => review.state !== 'open');
  const shown = tab === 'open' ? open.filter((review) => !notReviewedByMe || !review.reviewedByMe) : completed;
  const groups = groupBySession(shown);

  let empty = { title: 'No completed reviews', description: 'A review is completed when it is closed.' };
  if (tab === 'open') {
    empty =
      notReviewedByMe && open.length > 0
        ? { title: 'Nothing left for you', description: 'You have reviewed every open review.' }
        : {
            title: 'No open reviews',
            description: 'A workflow step or a session opens one on a page with the request_review tool.',
          };
  }

  return (
    <>
      <Head title={`Reviews — ${project.name}`} />
      <Box>
        <PageHeader
          title="Reviews"
          subtitle="Pages opened for feedback. On a review that holds a task, a member's verdict closes it and moves the task on, or runs its workflow again."
        />

        <Tabs value={tab} onChange={setTab} mb="md">
          <Tabs.List>
            <Tabs.Tab value="open">Open ({open.length})</Tabs.Tab>
            <Tabs.Tab value="completed">Completed ({completed.length})</Tabs.Tab>
          </Tabs.List>
        </Tabs>

        {tab === 'open' && (
          <Switch
            label="Not reviewed by me"
            checked={notReviewedByMe}
            onChange={(event) => setNotReviewedByMe(event.currentTarget.checked)}
            mb="md"
          />
        )}

        {groups.length === 0 ? (
          <Box
            style={{
              border: '1px solid var(--app-border-default)',
              borderRadius: 'var(--mantine-radius-md)',
              backgroundColor: 'var(--app-bg-paper)',
            }}
          >
            <EmptyState icon={<IconClipboardCheck size={22} />} title={empty.title} description={empty.description} />
          </Box>
        ) : (
          <Stack gap="md">
            {groups.map(([sessionId, rows]) => {
              const label = sessionId === null ? 'No session' : `Session #${sessionId}`;
              return (
                <Paper key={sessionId ?? 'none'} withBorder radius="md">
                  <Group justify="space-between" px="md" py="xs">
                    {sessionId === null ? (
                      <Text size="sm" fw={600}>
                        {label}
                      </Text>
                    ) : (
                      <Anchor
                        component={Link}
                        href={companyProjectSessionPath(project.id, sessionId)}
                        size="sm"
                        fw={600}
                        c="var(--app-text-primary)"
                      >
                        {label}
                      </Anchor>
                    )}
                    <Text size="xs" c="dimmed">
                      {plural(rows.length, 'review')}
                    </Text>
                  </Group>
                  <div role="list" aria-label={label}>
                    {rows.map((review) => (
                      <ReviewItem key={review.id} projectId={project.id} review={review} />
                    ))}
                  </div>
                </Paper>
              );
            })}
          </Stack>
        )}
      </Box>
    </>
  );
};

setPageLayout(ReviewsPage, persistentProjectLayout);

export default ReviewsPage;

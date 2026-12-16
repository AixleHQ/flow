import { Badge, Button, Group, Paper, Stack, Text, UnstyledButton } from '@mantine/core';

import type { PageReviewSubmission } from '@/types/generated';

import { formatDateTimeShort } from 'shared/lib/formatDate';
import { StatusBadge } from 'shared/ui/StatusBadge';

import type { CanvasAnchor } from './canvasMessages';
import { NOTE_LABEL_ORDER, NOTE_LABELS, quoted, SUBMISSION_VERDICTS } from './reviewNotes';

type SubmittedNote = PageReviewSubmission['notes'][number];

const placeText = (anchor: NonNullable<SubmittedNote['anchor']>) => {
  if (anchor.quote) return quoted(anchor.quote);
  return anchor.flowId ?? anchor.selector ?? null;
};

const anchorText = (anchor: SubmittedNote['anchor']) => {
  if (!anchor) return null;
  const place = placeText(anchor);
  if (!anchor.file) return place;
  const file = anchor.file.split('/').pop() ?? anchor.file;
  return place ? `${file}: ${place}` : file;
};

const canvasAnchor = (anchor: NonNullable<SubmittedNote['anchor']>): CanvasAnchor =>
  Object.fromEntries(
    Object.entries({
      selector: anchor.selector,
      flow_id: anchor.flowId,
      quote: anchor.quote,
      prefix: anchor.prefix,
      suffix: anchor.suffix,
      node: anchor.node,
      file: anchor.file,
    }).filter(([, value]) => typeof value === 'string' && value !== ''),
  );

function DeliveryLine({ submission }: { submission: PageReviewSubmission }) {
  if (submission.delivery === 'delivered') {
    return (
      <Text size="xs" c="dimmed">
        Reached the session{submission.deliveredAt && ` ${formatDateTimeShort(submission.deliveredAt)}`}
      </Text>
    );
  }
  if (submission.delivery === 'waiting') {
    return (
      <Text size="xs" c="dimmed">
        Waiting to reach the session
      </Text>
    );
  }
  if (submission.delivery === 'undeliverable') {
    return (
      <Text size="xs" c="var(--app-warning-fg)">
        Not delivered: the session that asked has ended
      </Text>
    );
  }
  return null;
}

function GroupedNotes({
  notes,
  onHighlight,
}: {
  notes: SubmittedNote[];
  onHighlight?: (anchor: CanvasAnchor) => void;
}) {
  return (
    <Stack gap="xs">
      {NOTE_LABEL_ORDER.map((label) => {
        const items = notes.filter((note) => note.label === label);
        if (items.length === 0) return null;
        return (
          <Stack key={label} gap={4}>
            <Text size="xs" fw={600} c="var(--app-text-secondary)">
              {NOTE_LABELS[label].group} ({items.length})
            </Text>
            <Stack gap={4} component="ul" m={0} p={0} style={{ listStyle: 'none' }}>
              {items.map((note, index) => {
                const place = anchorText(note.anchor);
                return (
                  <Text
                    key={index}
                    component="li"
                    size="sm"
                    style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}
                  >
                    {place && note.anchor && onHighlight ? (
                      <>
                        <UnstyledButton
                          onClick={() => note.anchor && onHighlight(canvasAnchor(note.anchor))}
                          aria-label={`Show ${place} on the page`}
                          display="inline"
                        >
                          <Text span size="xs" c="var(--app-primary)">
                            {place}
                          </Text>
                        </UnstyledButton>
                        {note.text && (
                          <Text span size="xs" c="dimmed">
                            {' — '}
                          </Text>
                        )}
                      </>
                    ) : (
                      place && (
                        <Text span size="xs" c="dimmed">
                          {place}
                          {note.text ? ' — ' : ''}
                        </Text>
                      )
                    )}
                    {note.text}
                  </Text>
                );
              })}
            </Stack>
          </Stack>
        );
      })}
    </Stack>
  );
}

export function ReviewSubmissionList({
  submissions,
  emptyText = 'No feedback yet',
  onAccept,
  onHighlight,
}: {
  submissions: PageReviewSubmission[];
  emptyText?: string;
  onAccept?: (submission: PageReviewSubmission) => void;
  onHighlight?: (anchor: CanvasAnchor) => void;
}) {
  if (submissions.length === 0) {
    return (
      <Text size="sm" c="dimmed">
        {emptyText}
      </Text>
    );
  }

  return (
    <Stack gap="sm" role="list" aria-label="Feedback">
      {submissions.map((submission) => {
        const verdict = SUBMISSION_VERDICTS[submission.verdict];
        return (
          <Paper
            key={submission.id}
            withBorder
            radius="md"
            p="sm"
            role="listitem"
            aria-label={`Feedback from ${submission.reviewerName}`}
          >
            <Stack gap="xs">
              <Group justify="space-between" gap="xs" wrap="nowrap">
                <Group gap={6} wrap="wrap" style={{ minWidth: 0 }}>
                  <Text size="sm" fw={600}>
                    {submission.reviewerName}
                  </Text>
                  {!submission.verified && (
                    <Badge size="xs" variant="outline" color="gray" tt="none">
                      unverified
                    </Badge>
                  )}
                  {submission.via === 'mcp' && (
                    <Text size="xs" c="dimmed">
                      via MCP
                    </Text>
                  )}
                </Group>
                {verdict && submission.verdict !== 'none' && (
                  <StatusBadge tone={verdict.tone}>{verdict.label}</StatusBadge>
                )}
              </Group>
              <Text size="xs" c="dimmed">
                {formatDateTimeShort(submission.createdAt)}
                {submission.pageVersion !== null && ` · on version ${submission.pageVersion}`}
              </Text>
              {submission.note && (
                <Text size="sm" style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                  {submission.note}
                </Text>
              )}
              {submission.notes.length > 0 && <GroupedNotes notes={submission.notes} onHighlight={onHighlight} />}
              <DeliveryLine submission={submission} />
              {onAccept && !submission.verified && submission.verdict !== 'none' && (
                <Group justify="flex-end">
                  <Button size="xs" variant="light" onClick={() => onAccept(submission)}>
                    Accept verdict
                  </Button>
                </Group>
              )}
            </Stack>
          </Paper>
        );
      })}
    </Stack>
  );
}

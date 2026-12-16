import { Group, Loader, Paper, Text } from '@mantine/core';
import { IconCircleCheck, IconCircleX } from '@tabler/icons-react';
import { useEffect, useState } from 'react';

import classes from './productTour.module.css';
import { fetchRunStatus, type RunStatus } from './runStatus';

interface TourRunIndicatorProps {
  projectId: number;
  runId: number;
  pollIntervalMs: number;
}

/** Keeps the member's run in sight while the tour walks them around the project. */
export function TourRunIndicator({ projectId, runId, pollIntervalMs }: TourRunIndicatorProps) {
  const [status, setStatus] = useState<RunStatus | null>(null);

  useEffect(() => {
    let cancelled = false;
    const poll = async () => {
      const next = await fetchRunStatus(projectId, runId);
      if (!cancelled && next) setStatus(next);
    };
    void poll();
    const timer = window.setInterval(poll, pollIntervalMs);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [projectId, runId, pollIntervalMs]);

  const finished = status?.finished ?? false;
  const completed = status?.state === 'completed';

  return (
    <Paper withBorder shadow="md" radius="md" p="sm" className={classes.runIndicator} role="status">
      <Group gap="xs" wrap="nowrap">
        {!finished && <Loader size="xs" />}
        {finished && completed && <IconCircleCheck size={18} color="var(--app-success-fg)" />}
        {finished && !completed && <IconCircleX size={18} color="var(--app-danger-fg)" />}
        <Text size="sm">
          {!finished && 'The agents are working on your card'}
          {finished && completed && 'Your one-pager is ready'}
          {finished && !completed && 'The run did not finish'}
        </Text>
      </Group>
    </Paper>
  );
}

import { Anchor, Group, Loader, Paper, Text } from '@mantine/core';
import { IconAlertTriangle, IconCircleCheck, IconCircleX } from '@tabler/icons-react';
import { useEffect, useState } from 'react';

import { agentLabel } from 'shared/ui/agentRuntimes';

import classes from './productTour.module.css';
import { fetchRunStatus, type RunStatus, signInAgainPath } from './runStatus';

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
  const loginAgent = finished ? null : (status?.auth_pause?.agent_type ?? null);

  return (
    <Paper withBorder shadow="md" radius="md" p="sm" className={classes.runIndicator} role="status">
      <Group gap="xs" wrap="nowrap">
        {!finished && !loginAgent && <Loader size="xs" />}
        {loginAgent && <IconAlertTriangle size={18} color="var(--app-warning-fg)" />}
        {finished && completed && <IconCircleCheck size={18} color="var(--app-success-fg)" />}
        {finished && !completed && <IconCircleX size={18} color="var(--app-danger-fg)" />}
        <Text size="sm">
          {!finished && !loginAgent && 'The agents are working on your card'}
          {loginAgent && `Paused: your ${agentLabel(loginAgent)} login was refused`}
          {finished && completed && 'Your one-pager is ready'}
          {finished && !completed && 'The run did not finish'}
        </Text>
        {loginAgent && (
          <Anchor size="sm" href={signInAgainPath(loginAgent)}>
            Sign in again
          </Anchor>
        )}
      </Group>
    </Paper>
  );
}

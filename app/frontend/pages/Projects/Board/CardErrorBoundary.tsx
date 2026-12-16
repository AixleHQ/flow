import { Paper, Text } from '@mantine/core';
import * as Sentry from '@sentry/react';
import { useEffect, useState, type ReactNode } from 'react';

import styles from './BoardPage.module.css';
import type { Task } from './types';

function CardCrashFallback({ task, href, resetError }: { task: Task; href?: string; resetError: () => void }) {
  const [crashedTask] = useState(task);

  // A fresh server list hands over a new task object; that is the moment to try the real card
  // again. Comparing against the task the card crashed on keeps the mount itself from resetting.
  useEffect(() => {
    if (task !== crashedTask) resetError();
  }, [task, crashedTask, resetError]);

  return (
    <Paper
      component={href ? 'a' : 'div'}
      href={href}
      draggable={href ? false : undefined}
      withBorder
      mb={8}
      bg="var(--app-bg-elevated)"
      className={styles.taskCard}
      style={{
        display: 'block',
        color: 'inherit',
        textDecoration: 'none',
        borderColor: 'var(--app-border-strong)',
        borderRadius: 8,
        padding: '12px 13px',
      }}
    >
      <Text size="xs" c="dimmed">
        #{task.number}
      </Text>
      <Text size="sm" fw={500}>
        {task.title}
      </Text>
    </Paper>
  );
}

export function CardErrorBoundary({ task, href, children }: { task: Task; href?: string; children: ReactNode }) {
  return (
    <Sentry.ErrorBoundary
      fallback={({ resetError }) => <CardCrashFallback task={task} href={href} resetError={resetError} />}
    >
      {children}
    </Sentry.ErrorBoundary>
  );
}

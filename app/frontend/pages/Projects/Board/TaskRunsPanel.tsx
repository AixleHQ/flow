import { Box, Button, Group, Stack, Tabs, Text } from '@mantine/core';
import { IconRefresh } from '@tabler/icons-react';
import type { ReactNode } from 'react';

import type TaskWorkflowRun from 'types/generated/TaskWorkflowRun';

import { formatDateTime } from 'shared/lib/formatDate';
import { runOwnerLabel } from 'shared/lib/runOwner';

import { formatCostCents, formatDuration } from './boardFormat';
import { RunStepTimeline } from './RunStepTimeline';
import { RunTileRow } from './RunTileRow';

// The task drawer's "Runs" tab: totals across the task's runs, then the run history —
// each entry the shared run tile, with the latest run also carrying its step timeline.
export function TaskRunsPanel({
  runs,
  projectId,
  canRetry,
  retrying,
  onRetry,
  budget,
}: {
  runs: TaskWorkflowRun[];
  projectId: number;
  canRetry: boolean;
  retrying: boolean;
  onRetry: () => void;
  // The task's budget section, shown above the totals.
  budget?: ReactNode;
}) {
  const latestRunId = runs[0]?.id;
  const succeeded = runs.filter((r) => r.state === 'completed' || r.state === 'succeeded').length;

  return (
    <Tabs.Panel value="runs" p="md" style={{ flex: 1, overflow: 'auto' }}>
      <Stack gap="md">
        {budget}
        {runs.length === 0 ? (
          <Text size="sm" c="dimmed" ta="center" py="xl">
            No runs yet.
          </Text>
        ) : (
          <>
            {/* Totals row */}
            <Group gap="lg" wrap="wrap">
              <Box>
                <Text size="xs" c="dimmed" tt="uppercase" fw={600} mb={2}>
                  Runs
                </Text>
                <Text size="sm" fw={600}>
                  {runs.length}
                </Text>
              </Box>
              <Box>
                <Text size="xs" c="dimmed" tt="uppercase" fw={600} mb={2}>
                  Success rate
                </Text>
                <Text size="sm" fw={600}>
                  {Math.round((succeeded / runs.length) * 100)}%
                </Text>
              </Box>
              {runs.some((r) => r.totalCostCents != null) && (
                <Box>
                  <Text size="xs" c="dimmed" tt="uppercase" fw={600} mb={2}>
                    Total cost
                  </Text>
                  <Text size="sm" ff="monospace" fw={600}>
                    {formatCostCents(runs.reduce((s, r) => s + (r.totalCostCents ?? 0), 0))}
                  </Text>
                </Box>
              )}
            </Group>

            {/* Run history */}
            <Stack gap={4}>
              {runs.map((run) => {
                const owner = runOwnerLabel(run.teamName, run.userName);
                return (
                  <Box key={run.id} p="xs" style={{ border: '1px solid var(--app-border-default)', borderRadius: 8 }}>
                    <RunTileRow
                      run={run}
                      projectId={projectId}
                      trailing={
                        <Group gap="xs" wrap="nowrap" style={{ flexShrink: 0 }}>
                          {run.durationSeconds != null && (
                            <Text size="xs" c="dimmed" ff="monospace" data-testid="run-duration">
                              {formatDuration(run.durationSeconds)}
                            </Text>
                          )}
                          <Text size="xs" c="dimmed">
                            {formatDateTime(run.createdAt)}
                          </Text>
                        </Group>
                      }
                    />
                    {owner && (
                      <Text size="xs" c="dimmed" mt={2}>
                        by {owner}
                      </Text>
                    )}

                    {/* Step timeline for first (latest) run */}
                    {run.id === latestRunId && (run.steps ?? []).length > 0 && (
                      <RunStepTimeline steps={run.steps ?? []} />
                    )}

                    {/* Retry in Runs tab for failed run (AC-56) — retry runs the column's bound
                      workflow, so the caller hides it when the task's column has none */}
                    {run.state === 'failed' && canRetry && (
                      <Box mt="xs">
                        <Button
                          size="compact-xs"
                          variant="outline"
                          color="red"
                          leftSection={<IconRefresh size={11} />}
                          loading={retrying}
                          onClick={onRetry}
                        >
                          Retry run
                        </Button>
                      </Box>
                    )}
                  </Box>
                );
              })}
            </Stack>
          </>
        )}
      </Stack>
    </Tabs.Panel>
  );
}

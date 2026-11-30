import { Accordion, Box, Group, Paper, Stack, Table, Text } from '@mantine/core';

import type TaskStatistics from 'types/generated/TaskStatistics';

import { formatDuration } from './boardFormat';

type ToolUsage = TaskStatistics['toolUsage'];
type ToolRow = ToolUsage['totals'][number];

function formatToolDuration(durationMs: number): string {
  return durationMs < 1000 ? `${durationMs}ms` : formatDuration(Math.round(durationMs / 1000));
}

function ToolTable({ tools }: { tools: ToolRow[] }) {
  return (
    <Table fz="xs" verticalSpacing={4} horizontalSpacing={8}>
      <Table.Thead>
        <Table.Tr>
          <Table.Th>Tool</Table.Th>
          <Table.Th ta="right">Calls</Table.Th>
          <Table.Th ta="right">Failures</Table.Th>
          <Table.Th ta="right">Duration</Table.Th>
        </Table.Tr>
      </Table.Thead>
      <Table.Tbody>
        {tools.map((t) => (
          <Table.Tr key={t.toolName}>
            <Table.Td>{t.toolName}</Table.Td>
            <Table.Td ta="right">{t.calls}</Table.Td>
            <Table.Td ta="right">{t.failures}</Table.Td>
            <Table.Td ta="right">{formatToolDuration(t.durationMs)}</Table.Td>
          </Table.Tr>
        ))}
      </Table.Tbody>
    </Table>
  );
}

// The platform tools the agents called on a task: all of it, then each workflow with its steps.
export function TaskToolUsage({ toolUsage }: { toolUsage: ToolUsage }) {
  return (
    <>
      <Group gap={6} mt="xl" mb="sm">
        <Text size="13px" fw={600} c="dimmed" tt="uppercase" style={{ letterSpacing: 0.5 }}>
          Tools
        </Text>
      </Group>
      <Paper p="md" radius="md" withBorder>
        {toolUsage.totals.length === 0 ? (
          <Text size="xs" c="dimmed">
            No tool calls recorded.
          </Text>
        ) : (
          <Stack gap="sm">
            <Box style={{ overflowX: 'auto' }}>
              <ToolTable tools={toolUsage.totals} />
            </Box>
            <Accordion multiple variant="separated">
              {toolUsage.workflows.map((w) => (
                <Accordion.Item key={w.workflowId} value={`workflow-${w.workflowId}`}>
                  <Accordion.Control>
                    <Text size="xs" fw={500}>
                      {w.workflowName}
                    </Text>
                  </Accordion.Control>
                  <Accordion.Panel>
                    <Stack gap="sm">
                      <ToolTable tools={w.tools} />
                      {w.steps.map((s) => (
                        <Box key={s.stepId}>
                          <Text size="11px" c="dimmed" fw={600} mb={4}>
                            {s.stepName}
                          </Text>
                          <ToolTable tools={s.tools} />
                        </Box>
                      ))}
                    </Stack>
                  </Accordion.Panel>
                </Accordion.Item>
              ))}
            </Accordion>
            <Text size="11px" c="dimmed">
              Counts the platform tools a session was allowed to call, from the release that added this table. Container
              tools count when they are dispatched. Calls to tools outside the session&apos;s entitlement and calls
              rejected for invalid arguments are not counted.
            </Text>
          </Stack>
        )}
      </Paper>
    </>
  );
}

import { Anchor, Badge, Box, Group, Skeleton, Table, Text } from '@mantine/core';
import { IconArchive, IconUsersGroup } from '@tabler/icons-react';
import type { MouseEvent } from 'react';

import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';

import { formatRelativeTime } from '../Board/boardFormat';
import { PRIORITY_COLORS, TASK_TYPE_COLORS, type Task } from '../Board/types';

import { columnLocation, type ListColumn } from './taskList';

export interface EpicRef {
  id: number;
  number: number;
  title: string;
}

const HEADERS: Array<[string, number | undefined]> = [
  ['#', 64],
  ['Title', undefined],
  ['Board › Column', 220],
  ['Assignee', 150],
  ['Type', 80],
  ['Priority', 96],
  ['Epic', 170],
  ['Updated', 96],
];

const SKELETON_ROWS = 8;
const SKELETON_WIDTHS = [30, 0, 140, 100, 40, 54, 110, 50];

const capitalize = (text: string) => text.charAt(0).toUpperCase() + text.slice(1);

const isModifiedClick = (event: MouseEvent) =>
  event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || event.button !== 0;

function Header() {
  return (
    <Table.Thead>
      <Table.Tr>
        {HEADERS.map(([label, width]) => (
          <ResourceTh key={label} w={width}>
            {label}
          </ResourceTh>
        ))}
      </Table.Tr>
    </Table.Thead>
  );
}

function Assignee({ task }: { task: Task }) {
  if (task.assigneeTeamId) {
    return (
      <Group gap={6} wrap="nowrap">
        <IconUsersGroup size={14} style={{ flexShrink: 0 }} />
        <Text size="sm" c="var(--app-text-secondary)" truncate>
          {task.assigneeTeamName}
        </Text>
      </Group>
    );
  }
  return (
    <Text size="sm" c="var(--app-text-secondary)" truncate>
      {task.assigneeName ?? '—'}
    </Text>
  );
}

/** Eight rows of placeholders under the header while the first page loads. */
export function TasksTableSkeleton() {
  return (
    <ResourceTableShell minWidth={1000}>
      <Table verticalSpacing="sm" layout="fixed" aria-busy="true" aria-label="Loading tasks">
        <Header />
        <Table.Tbody>
          {Array.from({ length: SKELETON_ROWS }, (_, row) => (
            <Table.Tr key={row}>
              {SKELETON_WIDTHS.map((width, cell) => (
                <Table.Td key={cell}>
                  <Skeleton height={11} width={width || 180 - row * 9} radius="sm" />
                </Table.Td>
              ))}
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </ResourceTableShell>
  );
}

export function TasksTable({
  rows,
  columnsById,
  epicsById,
  taskHref,
  onOpen,
}: {
  rows: Task[];
  columnsById: Map<number, ListColumn>;
  epicsById: Map<number, EpicRef>;
  taskHref: (task: Task) => string;
  onOpen: (taskNumber: number) => void;
}) {
  return (
    <ResourceTableShell minWidth={1000}>
      <Table verticalSpacing="sm" layout="fixed" highlightOnHover aria-label="Tasks">
        <Header />
        <Table.Tbody>
          {rows.map((task) => {
            const epic = task.parentTaskId ? epicsById.get(task.parentTaskId) : undefined;
            return (
              <Table.Tr key={task.id} onClick={() => onOpen(task.number)} style={{ cursor: 'pointer' }}>
                <Table.Td>
                  <Text size="sm" c="dimmed">
                    #{task.number}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <Group gap={6} wrap="nowrap">
                    <Anchor
                      href={taskHref(task)}
                      size="sm"
                      fw={500}
                      c="var(--app-text-primary)"
                      truncate
                      onClick={(event) => {
                        event.stopPropagation();
                        if (isModifiedClick(event)) return;
                        event.preventDefault();
                        onOpen(task.number);
                      }}
                    >
                      {task.title}
                    </Anchor>
                    {task.archived && (
                      <Badge size="xs" variant="light" color="gray" leftSection={<IconArchive size={9} />}>
                        Archived
                      </Badge>
                    )}
                  </Group>
                </Table.Td>
                <Table.Td>
                  <Text size="sm" c="var(--app-text-secondary)" truncate>
                    {columnLocation(columnsById.get(task.boardColumnId))}
                  </Text>
                </Table.Td>
                <Table.Td>
                  <Assignee task={task} />
                </Table.Td>
                <Table.Td>
                  {task.taskType !== 'not_specified' && (
                    <Badge
                      size="xs"
                      variant="filled"
                      style={{
                        backgroundColor: TASK_TYPE_COLORS[task.taskType] ?? 'var(--app-text-tertiary)',
                        color: 'var(--app-on-primary)',
                        fontWeight: 600,
                        fontSize: 10,
                      }}
                    >
                      {task.taskType}
                    </Badge>
                  )}
                </Table.Td>
                <Table.Td>
                  {task.priority && (
                    <Group gap={6} wrap="nowrap">
                      <Box
                        w={8}
                        h={8}
                        style={{
                          borderRadius: '50%',
                          backgroundColor: PRIORITY_COLORS[task.priority] ?? 'var(--app-text-tertiary)',
                          flexShrink: 0,
                        }}
                      />
                      <Text size="sm" c="var(--app-text-secondary)">
                        {capitalize(task.priority)}
                      </Text>
                    </Group>
                  )}
                </Table.Td>
                <Table.Td>
                  {epic && (
                    <Text size="sm" c="var(--app-text-secondary)" truncate>
                      #{epic.number} {epic.title}
                    </Text>
                  )}
                </Table.Td>
                <Table.Td>
                  <Text size="sm" c="var(--app-text-secondary)" style={{ whiteSpace: 'nowrap' }}>
                    {formatRelativeTime(task.updatedAt)}
                  </Text>
                </Table.Td>
              </Table.Tr>
            );
          })}
        </Table.Tbody>
      </Table>
    </ResourceTableShell>
  );
}

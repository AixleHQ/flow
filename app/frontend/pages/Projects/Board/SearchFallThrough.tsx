import { Link } from '@inertiajs/react';
import { Box, Button, Group, Loader, Stack, Text, UnstyledButton } from '@mantine/core';
import { IconSearchOff } from '@tabler/icons-react';
import { useEffect, useState } from 'react';

import type BoardTask from 'types/generated/BoardTask';

import { apiRequest } from 'shared/lib/apiFetch';
import { apiV1ProjectTasksPath, companyProjectBoardByKeyPath, companyProjectTaskPath } from 'shared/routes';
import { EmptyState } from 'shared/ui/EmptyState';

import { previousBoardKey } from './boardHistory';
import { searchedNumber } from './boardText';
import { columnPlace } from './columnGroups';
import type { ProjectColumn } from './types';

const LIMIT = 5;

type Lookup = { status: 'loading' } | { status: 'failed' } | { status: 'found'; tasks: BoardTask[] };

/**
 * What a board shows in place of its columns when its search finds nothing there: the matches on the
 * project's other boards, each opening its task where its column is.
 */
export function SearchFallThrough({
  projectId,
  board,
  search,
  query,
  projectColumns,
  onClearSearch,
}: {
  projectId: number;
  board: { key: string; name: string };
  search: string;
  /** The board's filters as the tasks API reads them, the search among them. */
  query: string;
  projectColumns: ProjectColumn[];
  onClearSearch: () => void;
}) {
  const [lookup, setLookup] = useState<Lookup>({ status: 'loading' });
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    let cancelled = false;
    setLookup({ status: 'loading' });
    const params = new URLSearchParams(query);
    params.set('exclude_board', board.key);
    params.set('limit', String(LIMIT));
    params.set('view', 'card');
    apiRequest<BoardTask[]>(`${apiV1ProjectTasksPath(projectId)}?${params.toString()}`).then(
      (tasks) => !cancelled && setLookup({ status: 'found', tasks }),
      () => !cancelled && setLookup({ status: 'failed' }),
    );
    return () => {
      cancelled = true;
    };
  }, [projectId, board.key, query, attempt]);

  const number = searchedNumber(search);

  if (lookup.status === 'found' && lookup.tasks.length === 0) {
    return number !== null ? (
      <EmptyState icon={<IconSearchOff size={22} />} title={`No task #${number} in this project.`} />
    ) : (
      <EmptyState
        icon={<IconSearchOff size={22} />}
        title="No matches in this project."
        action={
          <Button variant="default" size="xs" onClick={onClearSearch}>
            Clear search
          </Button>
        }
      />
    );
  }

  const hrefOf = (task: BoardTask) => {
    const boards = projectColumns.find((c) => c.id === task.boardColumnId)?.boards ?? [];
    if (boards.length === 0) return companyProjectTaskPath(projectId, task.number);
    const key =
      previousBoardKey(
        projectId,
        boards.map((b) => b.key),
      ) ?? boards[0].key;
    return companyProjectBoardByKeyPath(projectId, key, { n: task.number });
  };

  const placeOf = (task: BoardTask) => {
    const column = projectColumns.find((c) => c.id === task.boardColumnId);
    return column ? columnPlace(column.boards, column.name) : '';
  };

  return (
    <Box py="lg" maw={640}>
      <Text fw={600} size="sm">
        {`No matches on ${board.name}.`}
      </Text>
      {lookup.status === 'loading' && (
        <Group gap="xs" mt={6}>
          <Loader size={12} />
          <Text size="sm" c="dimmed">
            Searching other boards…
          </Text>
        </Group>
      )}
      {lookup.status === 'failed' && (
        <Group gap="sm" mt={6}>
          <Text size="sm" c="var(--app-danger-fg)">
            Couldn&apos;t search other boards.
          </Text>
          <Button variant="default" size="compact-xs" onClick={() => setAttempt((n) => n + 1)}>
            Try again
          </Button>
        </Group>
      )}
      {lookup.status === 'found' && (
        <>
          <Text size="sm" c="dimmed" mt={2} mb="xs">
            Found on other boards:
          </Text>
          <Stack gap={4}>
            {lookup.tasks.map((task) => (
              <UnstyledButton
                key={task.id}
                component={Link}
                href={hrefOf(task)}
                px="sm"
                py={6}
                style={{
                  display: 'flex',
                  alignItems: 'baseline',
                  gap: 8,
                  borderRadius: 6,
                  border: '1px solid var(--app-border-default)',
                  background: 'var(--app-bg-card)',
                }}
              >
                <Text size="xs" ff="monospace" c="dimmed" style={{ flexShrink: 0 }}>
                  {`#${task.number}`}
                </Text>
                <Text size="sm" truncate style={{ minWidth: 0 }}>
                  {task.title}
                </Text>
                <Text size="xs" c="dimmed" style={{ flexShrink: 0 }}>
                  {`· ${placeOf(task)}`}
                </Text>
              </UnstyledButton>
            ))}
          </Stack>
        </>
      )}
    </Box>
  );
}

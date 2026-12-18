import { Link } from '@inertiajs/react';
import { Badge, Group, Text, Tooltip } from '@mantine/core';

import { companyProjectBoardByKeyPath } from 'shared/routes';

import { NOT_ON_ANY_BOARD } from './columnGroups';
import type { BoardLabel } from './types';

export const BOARDS_TIP = 'From its column. Change the column to change the board.';

/** The boards that show a task: those that hold its column. Each chip opens its board with the task. */
export function TaskBoardsLine({
  projectId,
  taskNumber,
  boards,
}: {
  projectId: number;
  taskNumber: number;
  boards: BoardLabel[];
}) {
  return (
    <Tooltip label={BOARDS_TIP} withinPortal openDelay={300}>
      <Group gap={6} wrap="wrap" mih={24}>
        {boards.length === 0 ? (
          <Text size="sm" c="dimmed">
            {NOT_ON_ANY_BOARD}
          </Text>
        ) : (
          boards.map((board) => (
            <Badge
              key={board.key}
              component={Link}
              href={companyProjectBoardByKeyPath(projectId, board.key, { n: taskNumber })}
              aria-label={`${board.name}. ${BOARDS_TIP}`}
              variant="light"
              color="gray"
              radius="sm"
              tt="none"
              fw={500}
              style={{ cursor: 'pointer' }}
            >
              {board.name}
            </Badge>
          ))
        )}
      </Group>
    </Tooltip>
  );
}

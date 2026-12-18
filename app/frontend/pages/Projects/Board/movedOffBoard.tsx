import { router } from '@inertiajs/react';
import { Button, Group, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';

import { companyProjectBoardByKeyPath } from 'shared/routes';

import { NOT_ON_ANY_BOARD } from './columnGroups';
import type { BoardLabel } from './types';

/**
 * Says where tasks went when a move took them off the board open now: "#485 moved to QA › Testing."
 * with "Open QA", or "#485 moved to Not on any board › Icebox." with nothing to open.
 */
export function notifyMovedOffBoard({
  projectId,
  what,
  taskNumber,
  board,
  columnName,
}: {
  projectId: number;
  /** "#485", or "3 tasks". */
  what: string;
  /** The task the board opens with, for a single task. */
  taskNumber?: number;
  /** The first board that holds the column; null for a column on no board. */
  board: BoardLabel | null;
  columnName: string;
}) {
  const text = `${what} moved to ${board?.name ?? NOT_ON_ANY_BOARD} › ${columnName}.`;
  if (!board) {
    notifications.show({ message: text });
    return;
  }

  const href = companyProjectBoardByKeyPath(projectId, board.key, taskNumber ? { n: taskNumber } : undefined);
  const id = notifications.show({
    message: (
      <Group justify="space-between" gap="sm" wrap="nowrap">
        <Text size="sm">{text}</Text>
        <Button
          size="compact-xs"
          variant="light"
          onClick={() => {
            notifications.hide(id);
            router.visit(href);
          }}
        >
          {`Open ${board.name}`}
        </Button>
      </Group>
    ),
  });
}

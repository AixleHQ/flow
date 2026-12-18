import { router } from '@inertiajs/react';
import { Loader, Text } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { useEffect, useState } from 'react';

import type Board from 'types/generated/Board';

import { apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { apiV1ProjectKeyedBoardPath, companyProjectBoardByKeyPath, companyProjectBoardPath } from 'shared/routes';
import { ConfirmDeleteModal } from 'shared/ui/ConfirmDeleteModal';

import { previousBoardKey } from './boardHistory';
import { andJoin } from './boardText';
import type { BoardLabel } from './types';

const orphanNotice = (names: string[]) =>
  `${andJoin(names)} will not be on any board. The Column map still lists ${names.length === 1 ? 'it' : 'them'}.`;

export function DeleteBoardModal({
  opened,
  onClose,
  projectId,
  board,
  boards,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  board: { id: number; key: string; name: string };
  boards: BoardLabel[];
}) {
  // undefined while the columns that would lose their last board are being read.
  const [orphans, setOrphans] = useState<string[] | null | undefined>(undefined);

  useEffect(() => {
    if (!opened) return;
    let current = true;
    setOrphans(undefined);
    apiRequest<Board>(apiV1ProjectKeyedBoardPath(projectId, board.key))
      .then((shown) => current && setOrphans(shown.orphanedColumnNames ?? []))
      .catch(() => current && setOrphans(null));
    return () => {
      current = false;
    };
  }, [opened, projectId, board.key]);

  const destroy = async () => {
    try {
      await apiRequest(apiV1ProjectKeyedBoardPath(projectId, board.key), { method: 'DELETE' });
    } catch (error) {
      notifyApiFailure(error, 'The board was not deleted');
      return;
    }
    notifications.show({ message: `Deleted ${board.name}. Its columns and tasks are still in the project.` });
    const remaining = boards.filter((b) => b.key !== board.key).map((b) => b.key);
    const next = previousBoardKey(projectId, remaining) ?? remaining[0];
    router.visit(
      remaining.length > 1 && next ? companyProjectBoardByKeyPath(projectId, next) : companyProjectBoardPath(projectId),
    );
    onClose();
  };

  return (
    <ConfirmDeleteModal
      opened={opened}
      onClose={onClose}
      title={`Delete the ${board.name} board?`}
      itemId={board.id}
      description="This removes the grouping only. Columns and tasks stay in the project. Nothing moves and nothing is archived."
      preview={
        orphans === undefined ? (
          <Loader size="xs" />
        ) : orphans && orphans.length > 0 ? (
          <Text fz={13}>{orphanNotice(orphans)}</Text>
        ) : null
      }
      confirmLabel="Delete board"
      onConfirm={destroy}
    />
  );
}

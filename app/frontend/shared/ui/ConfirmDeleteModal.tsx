import { router } from '@inertiajs/react';
import { Box, Button, Group, Modal, Text } from '@mantine/core';
import { useState, type FC, type ReactNode } from 'react';

type DeleteRequest =
  | { basePath: string; onDeleteError?: () => void; onConfirm?: never }
  | {
      /** Deletes in place of the Inertia visit to `basePath/itemId`; the button spins until it settles. */
      onConfirm: () => Promise<void>;
      basePath?: never;
      onDeleteError?: never;
    };

type ConfirmDeleteModalProps = DeleteRequest & {
  opened: boolean;
  onClose: () => void;
  title: string;
  /** id of the item being deleted; the modal renders nothing while this is null */
  itemId: number | null;
  description: ReactNode;
  /** rendered inside the highlighted preview box, e.g. the item's name/icon */
  preview?: ReactNode;
  warning?: ReactNode;
  /** The confirm button's label: "Archive" where the entity is archived rather than deleted. */
  confirmLabel?: string;
  /** The item cannot be deleted now: the description says why, and Close replaces Cancel and Delete. */
  blocked?: boolean;
  /** Offered beside Close while `blocked`, e.g. a way to the items that stand in the way. */
  blockedAction?: ReactNode;
};

export const ConfirmDeleteModal: FC<ConfirmDeleteModalProps> = ({
  opened,
  onClose,
  title,
  itemId,
  basePath,
  description,
  preview,
  warning,
  onDeleteError,
  onConfirm,
  confirmLabel = 'Delete',
  blocked = false,
  blockedAction,
}) => {
  const [loading, setLoading] = useState(false);

  if (itemId === null) return null;

  const handleDelete = () => {
    setLoading(true);
    if (onConfirm) {
      void onConfirm().finally(() => setLoading(false));
      return;
    }
    router.delete(`${basePath}/${itemId}`, {
      preserveScroll: true,
      onSuccess: () => onClose(),
      onError: () => onDeleteError?.(),
      onFinish: () => setLoading(false),
    });
  };

  return (
    <Modal opened={opened} onClose={onClose} title={title} size="sm" centered>
      <Text fz={14} c="dimmed" mb="md">
        {description}
      </Text>

      {preview && (
        <Box
          p="sm"
          mb="md"
          style={{
            backgroundColor: 'var(--app-bg-deep)',
            borderRadius: 'var(--mantine-radius-sm)',
            display: 'flex',
            alignItems: 'center',
            gap: 12,
          }}
        >
          {preview}
        </Box>
      )}

      {warning && (
        <Text fz={13} c="var(--app-warning-fg)" mb="md">
          {warning}
        </Text>
      )}

      <Group justify="flex-end">
        {blocked ? (
          <>
            {blockedAction}
            <Button variant="default" onClick={onClose}>
              Close
            </Button>
          </>
        ) : (
          <>
            <Button variant="default" onClick={onClose} disabled={loading}>
              Cancel
            </Button>
            <Button color="red" onClick={handleDelete} loading={loading}>
              {confirmLabel}
            </Button>
          </>
        )}
      </Group>
    </Modal>
  );
};

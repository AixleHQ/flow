import { Button, Group, Modal, Text } from '@mantine/core';

interface SuspendSessionModalProps {
  opened: boolean;
  onClose: () => void;
  onConfirm: () => void;
  loading?: boolean;
  /** Whose session it is. */
  person: string | null | undefined;
  /** A page's agent, which the page's next message wakes without its owner. */
  pageAgent?: boolean;
}

/** Asked of a company admin before they suspend a session that is not theirs. */
export function SuspendSessionModal({
  opened,
  onClose,
  onConfirm,
  loading,
  person,
  pageAgent,
}: SuspendSessionModalProps) {
  return (
    <Modal
      opened={opened}
      onClose={onClose}
      title={person ? `Suspend ${person}’s session?` : 'Suspend this session?'}
      size="md"
      centered
    >
      <Text size="sm" mb="sm">
        Its container stops. Its files, its repositories’ changes and the conversation are kept for up to 30 days;
        running processes are not.
      </Text>
      <Text size="sm" mb="sm">
        {pageAgent
          ? 'This is a page’s agent: the next message on the page wakes it, and it continues from there.'
          : `${person ?? 'Its owner'} gets a message that you suspended it, and only they can restore it. If it is a step of a workflow run, the run waits until then.`}
      </Text>
      <Text size="sm" c="var(--app-warning-fg)" mb="md">
        If the files can’t be saved, the session is finished instead, and its run goes on without it.
      </Text>
      <Group justify="flex-end">
        <Button variant="default" onClick={onClose} disabled={loading}>
          Cancel
        </Button>
        <Button onClick={onConfirm} loading={loading}>
          Suspend
        </Button>
      </Group>
    </Modal>
  );
}

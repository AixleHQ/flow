import { Button, Group, Modal, Stack, Text } from '@mantine/core';

/** Asked before a verdict on a version that is not the page's latest closes the review. */
export function OlderVersionModal({
  opened,
  reviewer,
  version,
  latest,
  action,
  loading = false,
  onConfirm,
  onShowLatest,
  onClose,
}: {
  opened: boolean;
  /** Whose verdict it is; null for the member's own. */
  reviewer: string | null;
  version: number | null;
  latest: number;
  action: 'Submit' | 'Accept';
  loading?: boolean;
  onConfirm: () => void;
  onShowLatest: () => void;
  onClose: () => void;
}) {
  return (
    <Modal opened={opened} onClose={onClose} title={`Version ${latest} is out`}>
      <Stack gap="md">
        <Text size="sm">
          {reviewer
            ? `The verdict of ${reviewer} is about version ${version}.`
            : `Your verdict is about version ${version}, the one you have open.`}{' '}
          It closes the review without a look at version {latest}.
        </Text>
        <Group justify="flex-end" gap="xs">
          <Button variant="default" onClick={onShowLatest} disabled={loading}>
            Show version {latest}
          </Button>
          <Button onClick={onConfirm} loading={loading}>
            {action} for version {version}
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}

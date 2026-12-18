import { Button, Checkbox, Group, Modal, Stack, Text } from '@mantine/core';
import { useState, type FC } from 'react';

interface ConnectServerModalProps {
  server: { id: number; name: string } | null;
  onClose: () => void;
  /** `readTools`: the member agreed that Flow reads the server's tool list with this connection. */
  onConnect: (server: { id: number; name: string }, readTools: boolean) => void;
}

/**
 * Asks, before an OAuth connection starts, whether Flow may read the server's tool list
 * with it, for tool limits (docs/design/mcp-step-tool-allowlist.md §4.1). Flow reads the
 * list only then, never later in the background.
 */
export const ConnectServerModal: FC<ConnectServerModalProps> = ({ server, onClose, onConnect }) => {
  const [readTools, setReadTools] = useState(true);

  return (
    <Modal
      opened={!!server}
      onClose={onClose}
      title={`Connect ${server?.name ?? ''}`}
      closeButtonProps={{ 'aria-label': 'Close' }}
      styles={{ title: { fontSize: 17, fontWeight: 600 } }}
    >
      {server && (
        <Stack gap="md">
          <Text fz={13} c="var(--app-text-secondary)">
            You&apos;ll sign in to {server.name} and come back here.
          </Text>
          <Checkbox
            checked={readTools}
            onChange={(event) => setReadTools(event.currentTarget.checked)}
            label={`Also read ${server.name}'s tool list`}
            description="So you can limit a step to some of its tools. Flow reads tool names and descriptions once, right after you connect, and nothing else."
            p="sm"
            styles={{ label: { fontWeight: 500 } }}
            style={{
              borderRadius: 10,
              border: `1px solid ${readTools ? 'var(--app-primary)' : 'var(--app-border-default)'}`,
              background: readTools ? 'var(--app-action-selected)' : undefined,
            }}
          />
          <Group justify="flex-end" gap="xs">
            <Button variant="default" onClick={onClose}>
              Cancel
            </Button>
            <Button onClick={() => onConnect(server, readTools)}>Connect</Button>
          </Group>
        </Stack>
      )}
    </Modal>
  );
};

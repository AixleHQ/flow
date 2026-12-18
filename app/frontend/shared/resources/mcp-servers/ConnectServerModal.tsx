import { Button, Group, Modal, Stack, Text } from '@mantine/core';
import type { FC } from 'react';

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
export const ConnectServerModal: FC<ConnectServerModalProps> = ({ server, onClose, onConnect }) => (
  <Modal opened={!!server} onClose={onClose} title={`Connect ${server?.name ?? ''}`}>
    {server && (
      <Stack gap="md">
        <Text fz={13}>
          Flow can read the tool list of {server.name} with this connection once you are connected, so that a step can
          be limited to some of its tools by name. It reads the list only now, and nothing else.
        </Text>
        <Group justify="flex-end">
          <Button variant="default" onClick={() => onConnect(server, false)}>
            Connect only
          </Button>
          <Button onClick={() => onConnect(server, true)}>Connect and read tools</Button>
        </Group>
      </Stack>
    )}
  </Modal>
);

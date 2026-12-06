import { Button, Code, CopyButton, Group, Stack, Text } from '@mantine/core';
import { IconCheck, IconCopy } from '@tabler/icons-react';
import type { ReactNode } from 'react';

interface Props {
  trust: string;
  cloud: string;
  command: string;
  label: string;
  children?: ReactNode;
}

export function RolePermissions({ trust, cloud, command, label, children }: Props) {
  return (
    <Stack gap={4}>
      <Text size="sm" fw={600}>
        What the role can do
      </Text>
      <Text size="sm" c="dimmed">
        The {trust} only lets steps become the role. What they can do is the role&apos;s own permissions, granted in{' '}
        {cloud}: give it only what the steps need. For example:
      </Text>
      <Code block aria-label={label}>
        {command}
      </Code>
      {children}
      <Group justify="flex-end">
        <CopyButton value={command}>
          {({ copied, copy }) => (
            <Button
              size="compact-xs"
              variant="light"
              leftSection={copied ? <IconCheck size={12} /> : <IconCopy size={12} />}
              onClick={copy}
              aria-label={`Copy ${label.charAt(0).toLowerCase()}${label.slice(1)}`}
            >
              {copied ? 'Copied' : 'Copy command'}
            </Button>
          )}
        </CopyButton>
      </Group>
    </Stack>
  );
}

import { ActionIcon, Tooltip } from '@mantine/core';
import { IconHelp } from '@tabler/icons-react';
import type { ReactNode } from 'react';

// A (?) icon that explains something on hover or focus, so the explanation stays out of the layout.
export function HelpTip({ label, ariaLabel = 'More information' }: { label: ReactNode; ariaLabel?: string }) {
  return (
    <Tooltip label={label} multiline maw={300} withArrow events={{ hover: true, focus: true, touch: true }}>
      <ActionIcon variant="transparent" color="gray" size="xs" aria-label={ariaLabel}>
        <IconHelp size={14} />
      </ActionIcon>
    </Tooltip>
  );
}

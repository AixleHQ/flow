import { Group } from '@mantine/core';
import type { ReactNode } from 'react';

import { InfoHint } from 'shared/ui/InfoHint';

interface FieldLabelProps {
  children: ReactNode;
  /** The field's explanation, reachable by hover, keyboard focus and touch. Without one the label stands alone. */
  hint?: string;
}

/** A field's label with its explanation behind the shared info icon next to it. */
export function FieldLabel({ children, hint }: FieldLabelProps) {
  if (!hint) return <>{children}</>;
  return (
    <Group component="span" gap={4} wrap="nowrap" style={{ display: 'inline-flex' }}>
      <span>{children}</span>
      <InfoHint label={hint} size={14} />
    </Group>
  );
}

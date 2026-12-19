import { Popover, UnstyledButton } from '@mantine/core';
import { IconPlus } from '@tabler/icons-react';
import { useState } from 'react';

import styles from './BoardPage.module.css';
import { ColumnCombobox, type ColumnPick } from './ColumnCombobox';
import type { ProjectColumn } from './types';

const VERTICAL = {
  flex: '0 0 46px',
  minWidth: 46,
  maxWidth: 46,
  alignSelf: 'stretch',
  display: 'flex',
  flexDirection: 'column',
  alignItems: 'center',
  justifyContent: 'flex-start',
  gap: 10,
  padding: '12px 0',
} as const;

const HORIZONTAL = {
  flex: '0 0 220px',
  minWidth: 220,
  alignSelf: 'flex-start',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  gap: 6,
  height: 44,
  fontSize: 13,
  fontWeight: 500,
} as const;

/** The board's "Add column": a popover to put a project column on the board or create one. */
export function AddColumnControl({
  orientation,
  projectColumns,
  excludeIds,
  boardName,
  onPick,
}: {
  /** A strip beside the columns, or a pill on a board without any. */
  orientation: 'vertical' | 'horizontal';
  projectColumns: ProjectColumn[];
  excludeIds: number[];
  boardName: string;
  onPick: (pick: ColumnPick) => void;
}) {
  const [opened, setOpened] = useState(false);

  return (
    <Popover opened={opened} onChange={setOpened} position="bottom-start" width={380} shadow="md" withinPortal>
      <Popover.Target>
        <UnstyledButton
          className={styles.addColumnBtn}
          data-testid="add-column-control"
          data-orientation={orientation}
          style={orientation === 'vertical' ? VERTICAL : HORIZONTAL}
          onClick={() => setOpened((open) => !open)}
        >
          <IconPlus size={15} />
          {orientation === 'vertical' ? (
            <div style={{ writingMode: 'vertical-rl', fontSize: 13, fontWeight: 500, userSelect: 'none' }}>
              Add column
            </div>
          ) : (
            'Add column'
          )}
        </UnstyledButton>
      </Popover.Target>
      <Popover.Dropdown>
        <ColumnCombobox
          autoFocus
          withinPortal={false}
          projectColumns={projectColumns}
          excludeIds={excludeIds}
          boardName={boardName}
          onPick={(pick) => {
            setOpened(false);
            onPick(pick);
          }}
        />
      </Popover.Dropdown>
    </Popover>
  );
}

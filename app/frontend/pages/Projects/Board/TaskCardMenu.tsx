import { ActionIcon, Box, Menu, Text } from '@mantine/core';
import { IconArrowBarToDown, IconArrowBarToUp, IconArrowRight, IconDots } from '@tabler/icons-react';

import styles from './BoardPage.module.css';
import type { Column, Task } from './types';
import type { ColumnEdge } from './useBoardDnd';

const ICON_COLOR = 'var(--mantine-color-dimmed)';

export function TaskCardMenu({
  task,
  columns,
  isFirst,
  isLast,
  onMoveToEdge,
  onMoveToColumn,
}: {
  task: Task;
  /** The open board's columns, in its order. */
  columns: Column[];
  isFirst: boolean;
  isLast: boolean;
  onMoveToEdge: (taskId: number, edge: ColumnEdge) => void;
  onMoveToColumn: (taskId: number, columnId: number) => void;
}) {
  const otherColumns = columns.filter((c) => c.id !== task.boardColumnId);

  return (
    // The card around the menu is a link and a drag handle, and React events bubble to it from the
    // portalled dropdowns too.
    <Box
      className={styles.taskCardMenu}
      onClick={(e: React.MouseEvent) => {
        e.preventDefault();
        e.stopPropagation();
      }}
      onPointerDown={(e: React.PointerEvent) => e.stopPropagation()}
      onKeyDown={(e: React.KeyboardEvent) => e.stopPropagation()}
    >
      <Menu shadow="md" width={190} position="bottom-end" withinPortal>
        <Menu.Target>
          <ActionIcon size={20} variant="subtle" color="gray" aria-label={`Actions for #${task.number}`}>
            <IconDots size={14} />
          </ActionIcon>
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Item
            leftSection={<IconArrowBarToUp size={13} color={ICON_COLOR} />}
            disabled={isFirst}
            onClick={() => onMoveToEdge(task.id, 'top')}
          >
            Move to top
          </Menu.Item>
          <Menu.Item
            leftSection={<IconArrowBarToDown size={13} color={ICON_COLOR} />}
            disabled={isLast}
            onClick={() => onMoveToEdge(task.id, 'bottom')}
          >
            Move to bottom
          </Menu.Item>
          {otherColumns.length > 0 && (
            <Menu.Sub>
              <Menu.Sub.Target>
                <Menu.Sub.Item leftSection={<IconArrowRight size={13} color={ICON_COLOR} />}>
                  Move to column
                </Menu.Sub.Item>
              </Menu.Sub.Target>
              <Menu.Sub.Dropdown mah={320} style={{ overflowY: 'auto' }}>
                {otherColumns.map((column) => (
                  <Menu.Item key={column.id} onClick={() => onMoveToColumn(task.id, column.id)}>
                    <Text size="sm" truncate maw={220}>
                      {column.name}
                    </Text>
                  </Menu.Item>
                ))}
              </Menu.Sub.Dropdown>
            </Menu.Sub>
          )}
        </Menu.Dropdown>
      </Menu>
    </Box>
  );
}

import { Group, Menu, Text, TextInput, UnstyledButton } from '@mantine/core';
import { IconCheck, IconChevronDown, IconPlus, IconSitemap } from '@tabler/icons-react';
import { useState } from 'react';

import styles from './BoardPage.module.css';
import type { BoardRef } from './types';

const FIND_FROM = 8;

export function BoardSwitcher({
  boards,
  current,
  canCreate,
  onPick,
  onOpenMap,
  onNewBoard,
}: {
  boards: BoardRef[];
  current: { key: string; name: string };
  canCreate: boolean;
  onPick: (key: string) => void;
  onOpenMap: () => void;
  onNewBoard: () => void;
}) {
  const [query, setQuery] = useState('');
  const wanted = query.trim().toLowerCase();
  const shown =
    boards.length >= FIND_FROM && wanted
      ? boards.filter((b) => b.name.toLowerCase().includes(wanted) || b.key.toLowerCase().includes(wanted))
      : boards;

  return (
    <Menu shadow="md" width={280} position="bottom-start" onClose={() => setQuery('')}>
      <Menu.Target>
        <UnstyledButton className={styles.switcher} aria-label={`Board: ${current.name}`}>
          <span>{current.name}</span>
          <IconChevronDown size={14} color="var(--app-text-tertiary)" aria-hidden />
        </UnstyledButton>
      </Menu.Target>
      <Menu.Dropdown>
        {boards.length >= FIND_FROM && (
          <TextInput
            size="xs"
            mb={4}
            placeholder="Find a board"
            aria-label="Find a board"
            value={query}
            onChange={(event) => setQuery(event.currentTarget.value)}
          />
        )}
        {shown.map((board) => {
          const isCurrent = board.key === current.key;
          const tasks = `${board.tasksCount} ${board.tasksCount === 1 ? 'task' : 'tasks'}`;
          return (
            <Menu.Item
              key={board.key}
              aria-current={isCurrent ? 'page' : undefined}
              aria-label={`${board.name}, ${board.key}, ${tasks}`}
              leftSection={<IconCheck size={14} style={{ visibility: isCurrent ? 'visible' : 'hidden' }} aria-hidden />}
              rightSection={
                <Group gap={6} wrap="nowrap">
                  <span className={styles.keyChip}>{board.key}</span>
                  <Text span ff="var(--app-font-mono)" fz={11} c="dimmed" miw={16} ta="right">
                    {board.tasksCount}
                  </Text>
                </Group>
              }
              onClick={() => onPick(board.key)}
            >
              <Text span fz="sm" fw={isCurrent ? 600 : 400}>
                {board.name}
              </Text>
            </Menu.Item>
          );
        })}
        <Menu.Divider />
        <Menu.Item leftSection={<IconSitemap size={14} />} onClick={onOpenMap}>
          Column map
        </Menu.Item>
        {canCreate && (
          <Menu.Item leftSection={<IconPlus size={14} color="var(--app-primary)" />} onClick={onNewBoard}>
            New board
          </Menu.Item>
        )}
      </Menu.Dropdown>
    </Menu>
  );
}

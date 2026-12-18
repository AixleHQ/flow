import { Combobox, Group, Text, TextInput, useCombobox } from '@mantine/core';
import { IconPlus } from '@tabler/icons-react';
import { useEffect, useMemo, useState } from 'react';

import { sameColumnName } from './boardText';
import type { BoardLabel, ProjectColumn } from './types';

export type ColumnPick = { kind: 'existing'; column: ProjectColumn } | { kind: 'create'; name: string };

const SUGGESTIONS = 8;

// "Backlog" reads "Dev backlog" after a board name; "QA" stays "QA".
const afterBoardName = (name: string) => (/^[A-Z][a-z]/.test(name) ? name[0].toLowerCase() + name.slice(1) : name);

/**
 * Picks a project column for a board, or names a new one. Existing columns come first, with the
 * boards that hold them; creating a name the project already has suggests `<board> <name>` instead.
 */
export function ColumnCombobox({
  projectColumns,
  excludeIds,
  pendingNames = [],
  boardName,
  boardLabel = (board) => board.name,
  onPick,
  label = 'Add column',
  placeholder = 'Find a column or create one',
  autoFocus = false,
  withinPortal = true,
}: {
  projectColumns: ProjectColumn[];
  /** Columns already chosen; they are not offered again. */
  excludeIds: number[];
  /** Names of the new columns already chosen, which a new name must not repeat. */
  pendingNames?: string[];
  /** The board the column goes on, for the suggested name. */
  boardName: string;
  boardLabel?: (board: BoardLabel) => string;
  onPick: (pick: ColumnPick) => void;
  label?: string;
  placeholder?: string;
  autoFocus?: boolean;
  /** False inside a Popover, whose outside click would otherwise close it on an option click. */
  withinPortal?: boolean;
}) {
  const [search, setSearch] = useState('');
  const combobox = useCombobox({ onDropdownClose: () => combobox.resetSelectedOption() });
  const query = search.trim();

  const matches = useMemo(() => {
    const pool = projectColumns.filter((column) => !excludeIds.includes(column.id));
    if (!query) return pool.slice(0, SUGGESTIONS);
    const lower = query.toLowerCase();
    const exact = pool.filter((column) => sameColumnName(column.name, query));
    const partial = pool.filter(
      (column) => !sameColumnName(column.name, query) && column.name.toLowerCase().includes(lower),
    );
    return [...exact, ...partial];
  }, [projectColumns, excludeIds, query]);

  const taken =
    projectColumns.some((column) => sameColumnName(column.name, query)) ||
    pendingNames.some((name) => sameColumnName(name, query));
  const createName = !query ? null : taken ? `${boardName} ${afterBoardName(query)}` : query;

  const { selectFirstOption } = combobox;
  useEffect(() => {
    if (query) selectFirstOption();
  }, [query, selectFirstOption]);

  const where = (column: ProjectColumn) =>
    column.boards.length > 0 ? `on ${column.boards.map(boardLabel).join(', ')}` : 'not on any board';

  const submit = (value: string) => {
    if (value === 'create') {
      if (createName) onPick({ kind: 'create', name: createName });
    } else {
      const column = projectColumns.find((c) => `column-${c.id}` === value);
      if (column) onPick({ kind: 'existing', column });
    }
    setSearch('');
    combobox.resetSelectedOption();
  };

  return (
    <Combobox store={combobox} withinPortal={withinPortal} onOptionSubmit={submit} position="bottom-start" shadow="md">
      <Combobox.Target withExpandedAttribute>
        <TextInput
          value={search}
          aria-label={label}
          placeholder={placeholder}
          autoFocus={autoFocus}
          size="sm"
          onChange={(event) => {
            setSearch(event.currentTarget.value);
            combobox.openDropdown();
            combobox.updateSelectedOptionIndex();
          }}
          onFocus={() => combobox.openDropdown()}
          onClick={() => combobox.openDropdown()}
          onBlur={() => combobox.closeDropdown()}
        />
      </Combobox.Target>
      <Combobox.Dropdown>
        <Combobox.Options mah={260} style={{ overflowY: 'auto' }}>
          {matches.map((column) => (
            <Combobox.Option value={`column-${column.id}`} key={column.id}>
              <Text size="sm" span>
                {column.name}
              </Text>{' '}
              <Text size="sm" span c="dimmed">
                · {where(column)} — add to this board
              </Text>
            </Combobox.Option>
          ))}
          {createName && (
            <Combobox.Option value="create">
              <Group gap={6} wrap="nowrap">
                <IconPlus size={13} color="var(--app-primary)" aria-hidden />
                <Text size="sm" span c="var(--app-primary-strong)">
                  {`Create column "${createName}"`}
                </Text>
              </Group>
            </Combobox.Option>
          )}
          {matches.length === 0 && !createName && <Combobox.Empty>Type a column name</Combobox.Empty>}
        </Combobox.Options>
      </Combobox.Dropdown>
    </Combobox>
  );
}

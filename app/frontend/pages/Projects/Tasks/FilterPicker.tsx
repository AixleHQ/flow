import { Button, Combobox, Group, ScrollArea, Text, useCombobox } from '@mantine/core';
import { IconCheck } from '@tabler/icons-react';
import { Fragment, useMemo, useState, type ReactNode } from 'react';

export interface FilterOption {
  value: string;
  label: string;
  /** Options with a group are listed under its name, in the order the groups first appear. */
  group?: string;
}

const ALL = '__all__';
const SEARCHABLE_FROM = 8;

/**
 * A toolbar filter in the board's style ("Board: All"): one value, or several with `multiple`.
 * A long list gets a search box.
 */
export function FilterPicker({
  label,
  icon,
  options,
  selected,
  onChange,
  multiple = false,
}: {
  label: string;
  icon: ReactNode;
  options: FilterOption[];
  selected: string[];
  onChange: (selected: string[]) => void;
  multiple?: boolean;
}) {
  const [search, setSearch] = useState('');
  const searchable = options.length >= SEARCHABLE_FROM;
  const combobox = useCombobox({
    onDropdownClose: () => {
      combobox.resetSelectedOption();
      setSearch('');
    },
    onDropdownOpen: () => {
      if (searchable) combobox.focusSearchInput();
    },
  });

  const matches = useMemo(() => {
    const query = search.trim().toLowerCase();
    return query ? options.filter((option) => option.label.toLowerCase().includes(query)) : options;
  }, [options, search]);

  const groups = useMemo(() => {
    const byGroup = new Map<string, FilterOption[]>();
    for (const option of matches) {
      const group = option.group ?? '';
      byGroup.set(group, [...(byGroup.get(group) ?? []), option]);
    }
    return [...byGroup.entries()];
  }, [matches]);

  const summary =
    selected.length === 0
      ? 'All'
      : selected.length === 1
        ? (options.find((option) => option.value === selected[0])?.label ?? '1 selected')
        : `${selected.length} selected`;

  const submit = (value: string) => {
    if (multiple) {
      onChange(selected.includes(value) ? selected.filter((v) => v !== value) : [...selected, value]);
      return;
    }
    onChange(value === ALL ? [] : [value]);
    combobox.closeDropdown();
  };

  const option = (value: string, text: string) => {
    const isSelected = value === ALL ? selected.length === 0 : selected.includes(value);
    return (
      <Combobox.Option value={value} key={value} active={isSelected}>
        <Group gap={6} wrap="nowrap">
          <IconCheck size={12} style={{ flexShrink: 0, visibility: isSelected ? 'visible' : 'hidden' }} />
          <Text size="xs" fw={isSelected ? 600 : 400} style={{ wordBreak: 'break-word' }}>
            {text}
          </Text>
        </Group>
      </Combobox.Option>
    );
  };

  return (
    <Combobox store={combobox} width={260} position="bottom-start" shadow="md" withinPortal onOptionSubmit={submit}>
      <Combobox.Target targetType="button">
        <Button
          variant="default"
          size="xs"
          leftSection={icon}
          onClick={() => combobox.toggleDropdown()}
          styles={{
            root: {
              fontWeight: 400,
              color: selected.length > 0 ? 'var(--mantine-color-text)' : 'var(--mantine-color-dimmed)',
            },
          }}
        >
          {label}: {summary}
        </Button>
      </Combobox.Target>

      <Combobox.Dropdown>
        {searchable && (
          <Combobox.Search
            value={search}
            onChange={(e) => setSearch(e.currentTarget.value)}
            placeholder={`Search ${label.toLowerCase()}`}
            aria-label={`Search ${label.toLowerCase()}`}
          />
        )}
        <Combobox.Options>
          <ScrollArea.Autosize mah={280} type="scroll">
            {!multiple && !search && option(ALL, 'All')}
            {matches.length === 0 ? (
              <Combobox.Empty>Nothing found</Combobox.Empty>
            ) : (
              groups.map(([group, items]) =>
                group ? (
                  <Combobox.Group label={group} key={group}>
                    {items.map((item) => option(item.value, item.label))}
                  </Combobox.Group>
                ) : (
                  <Fragment key="">{items.map((item) => option(item.value, item.label))}</Fragment>
                ),
              )
            )}
          </ScrollArea.Autosize>
        </Combobox.Options>
        {multiple && selected.length > 0 && (
          <Combobox.Footer>
            <Button variant="subtle" color="gray" size="compact-xs" onClick={() => onChange([])}>
              Clear
            </Button>
          </Combobox.Footer>
        )}
      </Combobox.Dropdown>
    </Combobox>
  );
}

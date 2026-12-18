import { ActionIcon, Badge, Box, Group, SegmentedControl, Select, Stack, Text } from '@mantine/core';
import { IconFileText, IconSparkles, IconX } from '@tabler/icons-react';
import { useState, type CSSProperties, type FC, type ReactNode } from 'react';

import { accessOf, type PageAccess, type PageAccessValue, withAccess } from './pageAccess';

interface PageOption {
  id: number;
  name: string;
}

interface PageAccessListProps {
  pages: PageOption[];
  value: PageAccessValue;
  onChange: (value: PageAccessValue) => void;
  /** Pages the session already gets from the workflow's Base Resources. */
  inherited?: PageAccessValue;
  /** Shows that the pages a run makes come in for editing without being listed. */
  showMadeByRun?: boolean;
  readOnly?: boolean;
  inputStyle?: CSSProperties;
}

const META: Record<PageAccess, string> = {
  read: 'Reads the latest version',
  edit: 'Reads it and may publish new versions',
};

const rowStyle: CSSProperties = { borderTop: '1px solid var(--app-border-default)' };
const editIndicator = { indicator: { backgroundColor: 'var(--mantine-color-brand-filled)', boxShadow: 'none' } };

const Row: FC<{ icon: ReactNode; name: string; meta: string; muted?: boolean; children: ReactNode }> = ({
  icon,
  name,
  meta,
  muted = false,
  children,
}) => (
  <Group gap="sm" wrap="nowrap" px={14} py={9} role="listitem" aria-label={name} style={rowStyle}>
    {icon}
    <Stack gap={1} style={{ flex: 1, minWidth: 0 }}>
      <Text fz={13} fw={500} c={muted ? 'var(--app-text-secondary)' : undefined} truncate>
        {name}
      </Text>
      <Text fz={12} c="var(--app-text-secondary)" truncate>
        {meta}
      </Text>
    </Stack>
    {children}
  </Group>
);

const pageIcon = (muted = false) => (
  <IconFileText
    size={16}
    style={{ color: muted ? 'var(--app-text-tertiary)' : 'var(--app-text-secondary)', flexShrink: 0 }}
  />
);

const pillProps = { radius: 'xl', tt: 'none', fw: 500, fz: 12, style: { flexShrink: 0 } } as const;

/** Keeps the fixed rows' pills in line with the switches above them. */
const RemoveSlot: FC = () => <Box w={26} style={{ flexShrink: 0 }} />;

/**
 * One list of pages, each given to read or to edit (read and publish new versions).
 * A page is on it once, so it can never be both.
 */
export const PageAccessList: FC<PageAccessListProps> = ({
  pages,
  value,
  onChange,
  inherited,
  showMadeByRun = false,
  readOnly = false,
  inputStyle,
}) => {
  const [search, setSearch] = useState('');
  const listed = pages.filter((page) => accessOf(value, page.id) !== null);
  const fromWorkflow = inherited
    ? pages.filter((page) => accessOf(inherited, page.id) !== null && accessOf(value, page.id) === null)
    : [];
  const options = pages
    .filter((page) => accessOf(value, page.id) === null)
    .map((page) => ({ value: String(page.id), label: page.name }));
  const hasRows = listed.length > 0 || fromWorkflow.length > 0 || showMadeByRun;

  return (
    <Stack gap={0}>
      {!readOnly && (
        <Select
          data={options}
          value={null}
          searchValue={search}
          onSearchChange={setSearch}
          onChange={(picked) => {
            if (picked) onChange(withAccess(value, Number(picked), 'read'));
            setSearch('');
          }}
          searchable
          disabled={options.length === 0}
          placeholder={options.length === 0 ? 'Every page is on the list' : 'Add a page…'}
          aria-label="Add a page"
          nothingFoundMessage="No page by that name"
          styles={{ input: { fontSize: 13, ...inputStyle } }}
        />
      )}
      {hasRows && (
        <Box
          role="list"
          aria-label="Pages"
          style={{
            marginTop: readOnly ? 0 : 8,
            border: '1px solid var(--app-border-default)',
            borderRadius: 10,
            overflow: 'hidden',
          }}
        >
          <Box style={{ marginTop: -1 }}>
            {listed.map((page) => {
              const access = accessOf(value, page.id) ?? 'read';
              return (
                <Row key={page.id} icon={pageIcon()} name={page.name} meta={META[access]}>
                  <SegmentedControl
                    size="xs"
                    value={access}
                    onChange={(next) => onChange(withAccess(value, page.id, next as PageAccess))}
                    disabled={readOnly}
                    data={[
                      { value: 'read', label: 'Read' },
                      { value: 'edit', label: 'Edit' },
                    ]}
                    aria-label={`Access to ${page.name}`}
                    styles={access === 'edit' ? editIndicator : undefined}
                    style={{ flexShrink: 0 }}
                  />
                  {readOnly ? (
                    <RemoveSlot />
                  ) : (
                    <ActionIcon
                      variant="subtle"
                      color="gray"
                      size={26}
                      onClick={() => onChange(withAccess(value, page.id, null))}
                      aria-label={`Remove ${page.name}`}
                    >
                      <IconX size={14} />
                    </ActionIcon>
                  )}
                </Row>
              );
            })}
            {fromWorkflow.map((page) => (
              <Row key={page.id} icon={pageIcon(true)} name={page.name} meta="From Base Resources" muted>
                <Badge {...pillProps} variant="default">
                  {inherited && accessOf(inherited, page.id) === 'edit' ? 'Edit · workflow' : 'Read · workflow'}
                </Badge>
                <RemoveSlot />
              </Row>
            ))}
            {showMadeByRun && (
              <Row
                icon={<IconSparkles size={16} style={{ color: 'var(--accent-text)', flexShrink: 0 }} />}
                name="Pages this run makes"
                meta="And those its board task made in earlier runs"
              >
                <Badge {...pillProps} variant="light" color="brand">
                  Edit · automatic
                </Badge>
                <RemoveSlot />
              </Row>
            )}
          </Box>
        </Box>
      )}
    </Stack>
  );
};

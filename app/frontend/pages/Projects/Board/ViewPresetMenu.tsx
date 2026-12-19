import { router } from '@inertiajs/react';
import { ActionIcon, Badge, Button, Checkbox, Group, Menu, Modal, Stack, Text, TextInput } from '@mantine/core';
import {
  IconAdjustmentsHorizontal,
  IconBookmark,
  IconBug,
  IconCheck,
  IconChevronDown,
  IconPlus,
  IconUser,
  IconX,
} from '@tabler/icons-react';
import { useMemo, useState } from 'react';

import type BoardViewPreset from 'types/generated/BoardViewPreset';

import { apiMutate } from 'shared/lib/apiFetch';
import { apiV1ProjectViewPresetsPath, apiV1ProjectViewPresetPath } from 'shared/routes';

import { jsonHeaders, type BoardFilters } from './types';
import {
  EMPTY_VIEW_FILTERS,
  boardFiltersToView,
  hasViewFilters,
  sameViewFilters,
  savedViewFilters,
  viewFiltersFromSaved,
  viewToBoardFilters,
  withoutBoardFilters,
  type ViewFilters,
} from './viewFilters';

interface CommonProps {
  projectId: number;
  /** The project's saved views: the board toolbar and the Tasks list share them. */
  viewPresets: BoardViewPreset[];
  currentUserId: number;
  /** False for a viewer: saving and deleting a view are changes. */
  canSave?: boolean;
}

/** The board's own filters. */
interface BoardFilterProps extends CommonProps {
  filters: BoardFilters;
  onApplyFilters: (filters: BoardFilters) => void;
}

/** Every filter a saved view holds. */
interface ViewFilterProps extends CommonProps {
  viewFilters: ViewFilters;
  onApplyViewFilters: (filters: ViewFilters) => void;
  /** On a board, a view applies every filter except the board ones. */
  onBoard?: boolean;
}

interface Preset {
  id: string;
  name: string;
  filters: ViewFilters;
}

export function ViewPresetMenu(props: BoardFilterProps | ViewFilterProps) {
  const { projectId, viewPresets, currentUserId, canSave = true } = props;
  const [saveOpen, setSaveOpen] = useState(false);
  const [saveName, setSaveName] = useState('');
  const [saveShared, setSaveShared] = useState(false);
  const [saving, setSaving] = useState(false);

  const current = 'viewFilters' in props ? props.viewFilters : boardFiltersToView(props.filters);

  // What a view becomes once applied here, so the menu can tell which one is showing.
  const applied = (filters: ViewFilters): ViewFilters => {
    if (!('viewFilters' in props)) return boardFiltersToView(viewToBoardFilters(filters));
    return props.onBoard ? withoutBoardFilters(filters) : filters;
  };

  const apply = (filters: ViewFilters) => {
    if ('viewFilters' in props) props.onApplyViewFilters(applied(filters));
    else props.onApplyFilters(viewToBoardFilters(filters));
  };

  const hasActiveFilters =
    'viewFilters' in props
      ? hasViewFilters(props.viewFilters)
      : !!(
          props.filters.assigneeId ||
          props.filters.assigneeTeamId ||
          props.filters.taskType ||
          props.filters.priority ||
          props.filters.tags.length > 0 ||
          props.filters.search
        );

  const builtInPresets = useMemo(
    () => [
      {
        id: 'my-work',
        name: 'My Work',
        icon: <IconUser size={14} />,
        filters: { ...EMPTY_VIEW_FILTERS, assigneeId: String(currentUserId) },
      },
      {
        id: 'all-bugs',
        name: 'All Bugs',
        icon: <IconBug size={14} />,
        filters: { ...EMPTY_VIEW_FILTERS, taskType: 'bug' },
      },
    ],
    [currentUserId],
  );

  const savedPresets = useMemo(
    () =>
      viewPresets.map((preset) => ({
        preset,
        filters: viewFiltersFromSaved(preset.filters as Record<string, unknown>),
      })),
    [viewPresets],
  );

  const showing: Preset | undefined = [
    ...builtInPresets,
    ...savedPresets.map(({ preset, filters }) => ({ id: String(preset.id), name: preset.name, filters })),
  ].find(({ filters }) => {
    const shown = applied(filters);
    return hasViewFilters(shown) && sameViewFilters(shown, current);
  });

  const check = (id: string) => (
    <IconCheck size={14} style={{ visibility: showing?.id === id ? 'visible' : 'hidden' }} />
  );

  const handleSave = async () => {
    if (!saveName.trim()) return;
    setSaving(true);
    const saved = await apiMutate(apiV1ProjectViewPresetsPath(projectId), {
      method: 'POST',
      headers: jsonHeaders,
      body: JSON.stringify({
        boardViewPreset: { name: saveName.trim(), shared: saveShared, filters: savedViewFilters(current) },
      }),
    });
    if (saved) {
      router.reload({ only: ['view_presets'] });
      setSaveOpen(false);
      setSaveName('');
      setSaveShared(false);
    }
    setSaving(false);
  };

  const handleDelete = async (presetId: number) => {
    if (await apiMutate(apiV1ProjectViewPresetPath(projectId, presetId), { method: 'DELETE' })) {
      router.reload({ only: ['view_presets'] });
    }
  };

  return (
    <>
      <Menu shadow="md" width={240} position="bottom-start">
        <Menu.Target>
          <Button
            variant="default"
            size="xs"
            leftSection={<IconAdjustmentsHorizontal size={13} />}
            rightSection={<IconChevronDown size={11} />}
            styles={{ root: { fontWeight: 400 } }}
          >
            {showing?.name ?? 'Presets'}
          </Button>
        </Menu.Target>
        <Menu.Dropdown>
          <Menu.Label>Built-in</Menu.Label>
          {builtInPresets.map((bp) => (
            <Menu.Item key={bp.id} leftSection={bp.icon} rightSection={check(bp.id)} onClick={() => apply(bp.filters)}>
              {bp.name}
            </Menu.Item>
          ))}

          {savedPresets.length > 0 && (
            <>
              <Menu.Divider />
              <Menu.Label>Saved</Menu.Label>
              {savedPresets.map(({ preset: vp, filters }) => (
                <Menu.Item
                  key={vp.id}
                  onClick={() => apply(filters)}
                  rightSection={
                    <Group gap={4} wrap="nowrap">
                      {check(String(vp.id))}
                      {canSave && vp.userId === currentUserId ? (
                        <ActionIcon
                          size="xs"
                          variant="subtle"
                          color="red"
                          onClick={(e) => {
                            e.stopPropagation();
                            handleDelete(vp.id);
                          }}
                        >
                          <IconX size={12} />
                        </ActionIcon>
                      ) : null}
                    </Group>
                  }
                  leftSection={<IconBookmark size={14} />}
                >
                  <Group gap={4}>
                    <Text size="sm">{vp.name}</Text>
                    {vp.shared && (
                      <Badge size="xs" variant="light" color="gray">
                        shared
                      </Badge>
                    )}
                  </Group>
                </Menu.Item>
              ))}
            </>
          )}

          {canSave && hasActiveFilters && (
            <>
              <Menu.Divider />
              <Menu.Item leftSection={<IconPlus size={14} />} onClick={() => setSaveOpen(true)}>
                Save current filters
              </Menu.Item>
            </>
          )}
        </Menu.Dropdown>
      </Menu>

      <Modal opened={saveOpen} onClose={() => setSaveOpen(false)} title="Save Filter Preset" centered size="sm">
        <Stack gap="md">
          <TextInput
            label="Preset name"
            placeholder="e.g. Sprint 5 tasks"
            value={saveName}
            onChange={(e) => setSaveName(e.currentTarget.value)}
            autoFocus
            onKeyDown={(e) => {
              if (e.key === 'Enter') handleSave();
            }}
          />
          <Checkbox
            label="Share with team members"
            checked={saveShared}
            onChange={(e) => setSaveShared(e.currentTarget.checked)}
          />
          <Group justify="flex-end">
            <Button variant="outline" onClick={() => setSaveOpen(false)}>
              Cancel
            </Button>
            <Button onClick={handleSave} loading={saving} disabled={!saveName.trim()}>
              Save
            </Button>
          </Group>
        </Stack>
      </Modal>
    </>
  );
}

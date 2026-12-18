import { DndContext, PointerSensor, closestCorners, useSensor, useSensors, type DragEndEvent } from '@dnd-kit/core';
import { SortableContext, arrayMove, useSortable, verticalListSortingStrategy } from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { router } from '@inertiajs/react';
import { ActionIcon, Box, Button, Group, Modal, Stack, Text, TextInput } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { IconGripVertical, IconX } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

import type Board from 'types/generated/Board';

import { ApiError, apiMutate, apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import {
  apiV1ProjectKeyedBoardPath,
  apiV1ProjectKeyedBoardsPath,
  companyProjectBoardByKeyPath,
  reorderApiV1ProjectColumnsPath,
} from 'shared/routes';

import { rememberBoardLeft } from './boardHistory';
import { boardKeyError, boardNameError, deriveBoardKey, keyInput } from './boardKey';
import { sameColumnName } from './boardText';
import { ColumnCombobox, type ColumnPick } from './ColumnCombobox';
import { jsonHeaders, type BoardLabel, type ProjectColumn } from './types';

interface Chosen {
  uid: string;
  columnId: number | null;
  name: string;
}

type Field = 'sole' | 'name' | 'key' | 'columns';
type FieldErrors = Partial<Record<Field, string>>;

const SUBTITLE =
  'Same people, workflows and secrets, a different process. Different people or tools? Create a project.';

const refusalCode = (error: unknown) =>
  error instanceof ApiError ? (error.body as { code?: string } | undefined)?.code : undefined;

// The server words a taken board name "<Board> already exists. Pick another name."; a taken column
// name says where that column is ("… already exists on Dev. …", "… (not on any board). …").
const boardNameTaken = (message: string) => / already exists\. Pick another name\.$/.test(message);

function fieldOf(error: unknown): Field | null {
  if (!(error instanceof ApiError)) return null;
  switch (refusalCode(error)) {
    case 'name_required':
      return 'name';
    case 'name_taken':
      return boardNameTaken(error.message) ? 'name' : 'columns';
    case 'invalid_key':
      return 'key';
    case 'no_columns':
      return 'columns';
    default:
      return null;
  }
}

export function NewBoardDialog({
  opened,
  onClose,
  projectId,
  boards,
  soleBoard,
  currentKey,
  projectColumns,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  boards: BoardLabel[];
  /** The project's only board, named anew as the second one is created. Null with 2+ boards. */
  soleBoard: { key: string; name: string; version?: number } | null;
  /** The board open now, which the new board's page then counts as the one opened before it. */
  currentKey?: string;
  projectColumns: ProjectColumn[];
}) {
  const [name, setName] = useState('');
  const [key, setKey] = useState('');
  const [keyEdited, setKeyEdited] = useState(false);
  const [sole, setSole] = useState(soleBoard);
  const [soleName, setSoleName] = useState(soleBoard?.name ?? '');
  const [chosen, setChosen] = useState<Chosen[]>([]);
  const [touched, setTouched] = useState<Partial<Record<Field, boolean>>>({});
  const [serverErrors, setServerErrors] = useState<FieldErrors>({});
  const [saving, setSaving] = useState(false);
  const nextUid = useRef(0);

  useEffect(() => {
    if (!opened) return;
    setName('');
    setKey('');
    setKeyEdited(false);
    setSole(soleBoard);
    setSoleName(soleBoard?.name ?? '');
    setChosen([]);
    setTouched({});
    setServerErrors({});
    setSaving(false);
    // Only a fresh open starts over: props refreshed behind an open dialog keep what was typed.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened]);

  const soleKey = sole ? (deriveBoardKey(soleName, []) ?? sole.key) : null;
  const others: BoardLabel[] = sole && soleKey ? [{ key: soleKey, name: soleName.trim() || sole.name }] : boards;
  const effectiveKey = keyEdited
    ? key
    : (deriveBoardKey(
        name,
        others.map((b) => b.key),
      ) ?? '');

  const errors: FieldErrors = {
    sole: sole && !soleName.trim() ? 'Name is required.' : undefined,
    name: boardNameError(name, others) ?? undefined,
    key: boardKeyError(effectiveKey, others) ?? undefined,
    columns: chosen.length === 0 ? 'Add at least one column.' : undefined,
  };
  const valid = !errors.sole && !errors.name && !errors.key && !errors.columns;
  const shown: FieldErrors = {
    sole: serverErrors.sole ?? (touched.sole ? errors.sole : undefined),
    name: serverErrors.name ?? (touched.name ? errors.name : undefined),
    key: serverErrors.key ?? (touched.name || touched.key ? errors.key : undefined),
    columns: serverErrors.columns ?? (touched.name || touched.columns ? errors.columns : undefined),
  };

  const edit = (field: Field) => {
    setTouched((t) => ({ ...t, [field]: true }));
    setServerErrors((e) => ({ ...e, [field]: undefined }));
  };

  const boardLabel = (board: BoardLabel) =>
    sole && board.key === sole.key ? soleName.trim() || sole.name : board.name;

  const requestClose = useUnsavedChanges({
    opened,
    dirty: !!name || keyEdited || chosen.length > 0 || (!!sole && soleName !== sole.name),
    saving,
    onClose,
  });

  const pick = (choice: ColumnPick) => {
    nextUid.current += 1;
    const uid = `chosen-${nextUid.current}`;
    setChosen((prev) => [
      ...prev,
      choice.kind === 'existing'
        ? { uid, columnId: choice.column.id, name: choice.column.name }
        : { uid, columnId: null, name: choice.name },
    ]);
    edit('columns');
  };

  const remove = (uid: string) => {
    setChosen((prev) => prev.filter((c) => c.uid !== uid));
    edit('columns');
  };

  const sensors = useSensors(useSensor(PointerSensor, { activationConstraint: { distance: 5 } }));
  const handleDragEnd = ({ active, over }: DragEndEvent) => {
    if (!over || active.id === over.id) return;
    setChosen((prev) =>
      arrayMove(
        prev,
        prev.findIndex((c) => c.uid === active.id),
        prev.findIndex((c) => c.uid === over.id),
      ),
    );
  };

  const renameSoleBoard = async (): Promise<string | null | false> => {
    if (!sole || !soleKey) return currentKey ?? null;
    const wanted = soleName.trim();
    if (wanted === sole.name && soleKey === sole.key) return sole.key;
    try {
      const path = apiV1ProjectKeyedBoardPath(projectId, sole.key);
      const version = sole.version ?? (await apiRequest<Board>(path)).version;
      const renamed = await apiRequest<Board>(path, {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify({ version, name: wanted, key: soleKey }),
      });
      setSole({ key: renamed.key, name: renamed.name, version: renamed.version });
      return renamed.key;
    } catch (error) {
      if (fieldOf(error)) setServerErrors({ sole: (error as ApiError).message });
      else notifyApiFailure(error, 'The current board was not renamed');
      return false;
    }
  };

  const create = async () => {
    if (!valid || saving) return;
    setSaving(true);

    const leftKey = await renameSoleBoard();
    if (leftKey === false) {
      setSaving(false);
      return;
    }

    let created: Board;
    try {
      created = await apiRequest<Board>(apiV1ProjectKeyedBoardsPath(projectId), {
        method: 'POST',
        headers: jsonHeaders,
        body: JSON.stringify({
          name: name.trim(),
          key: effectiveKey,
          columnIds: chosen.flatMap((c) => (c.columnId === null ? [] : [c.columnId])),
          newColumns: chosen.filter((c) => c.columnId === null).map((c) => ({ name: c.name })),
        }),
      });
    } catch (error) {
      const field = fieldOf(error);
      if (field) setServerErrors({ [field]: (error as ApiError).message });
      else notifyApiFailure(error, 'The board was not created');
      setSaving(false);
      return;
    }

    // The server puts new columns after the existing ones; the list may have them anywhere.
    const placed = created.boardColumns ?? [];
    const order = chosen.flatMap((c) => {
      const id = c.columnId ?? placed.find((p) => sameColumnName(p.name, c.name))?.id;
      return id === undefined ? [] : [id];
    });
    if (order.length === placed.length && order.some((id, i) => id !== placed[i].id)) {
      await apiMutate(reorderApiV1ProjectColumnsPath(projectId), {
        method: 'PATCH',
        headers: jsonHeaders,
        body: JSON.stringify({ board: created.key, columnIds: order }),
      });
    }

    notifications.show({ message: `Created ${created.name}.` });
    if (leftKey) rememberBoardLeft(projectId, leftKey);
    onClose();
    router.visit(companyProjectBoardByKeyPath(projectId, created.key));
  };

  const where = (columnId: number | null) => {
    const column = columnId === null ? null : projectColumns.find((c) => c.id === columnId);
    if (!column) return 'New column';
    return column.boards.length > 0 ? `on ${column.boards.map(boardLabel).join(', ')}` : 'not on any board';
  };

  return (
    <Modal opened={opened} onClose={requestClose} title="New board" size={620} centered>
      <Text size="sm" c="dimmed" mb="md">
        {SUBTITLE}
      </Text>
      <Stack gap="md">
        {sole && (
          <TextInput
            label="Name the current board"
            description="Both names show in the board switcher from now on."
            inputWrapperOrder={['label', 'input', 'description', 'error']}
            value={soleName}
            error={shown.sole}
            onChange={(event) => {
              setSoleName(event.currentTarget.value);
              edit('sole');
            }}
          />
        )}
        <Group gap="sm" align="flex-start" wrap="nowrap">
          <TextInput
            label="Name"
            data-autofocus
            style={{ flex: 1 }}
            value={name}
            error={shown.name}
            onChange={(event) => {
              setName(event.currentTarget.value);
              edit('name');
            }}
          />
          <TextInput
            label="Key"
            w={120}
            maxLength={5}
            value={effectiveKey}
            error={shown.key}
            styles={{ input: { fontFamily: 'var(--app-font-mono)' } }}
            onChange={(event) => {
              setKey(keyInput(event.currentTarget.value));
              setKeyEdited(true);
              edit('key');
            }}
          />
        </Group>
        <Box>
          <Text size="sm" fw={500} mb={4}>
            Columns
          </Text>
          <ColumnCombobox
            projectColumns={projectColumns}
            excludeIds={chosen.flatMap((c) => (c.columnId === null ? [] : [c.columnId]))}
            pendingNames={chosen.filter((c) => c.columnId === null).map((c) => c.name)}
            boardName={name.trim() || 'New'}
            boardLabel={boardLabel}
            label="Columns"
            onPick={pick}
          />
          <DndContext sensors={sensors} collisionDetection={closestCorners} onDragEnd={handleDragEnd}>
            <SortableContext items={chosen.map((c) => c.uid)} strategy={verticalListSortingStrategy}>
              {chosen.map((c, index) => (
                <ChosenColumnRow
                  key={c.uid}
                  chosen={c}
                  where={where(c.columnId)}
                  first={index === 0}
                  onRemove={() => remove(c.uid)}
                />
              ))}
            </SortableContext>
          </DndContext>
          {shown.columns && (
            <Text size="xs" c="var(--app-danger-fg)" mt={6} role="alert">
              {shown.columns}
            </Text>
          )}
        </Box>
      </Stack>
      <Group justify="flex-end" gap="sm" mt="lg">
        <Button variant="default" onClick={requestClose}>
          Cancel
        </Button>
        <Button onClick={() => void create()} disabled={!valid} loading={saving}>
          Create board
        </Button>
      </Group>
    </Modal>
  );
}

function ChosenColumnRow({
  chosen,
  where,
  first,
  onRemove,
}: {
  chosen: Chosen;
  where: string;
  first: boolean;
  onRemove: () => void;
}) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: chosen.uid });
  return (
    <Group
      ref={setNodeRef}
      gap={8}
      wrap="nowrap"
      mt={6}
      px={10}
      py={7}
      style={{
        transform: CSS.Transform.toString(transform),
        transition,
        opacity: isDragging ? 0.4 : 1,
        border: '1px solid var(--app-border-default)',
        borderRadius: 6,
        background: 'var(--app-bg-card)',
      }}
    >
      <Box
        {...attributes}
        {...listeners}
        aria-label={`Move ${chosen.name}`}
        style={{ cursor: 'grab', display: 'flex' }}
      >
        <IconGripVertical size={14} color="var(--app-text-tertiary)" />
      </Box>
      <Text size="sm" fw={500}>
        {chosen.name}
      </Text>
      <Text size="xs" c="var(--app-text-tertiary)">
        {where}
      </Text>
      <Box style={{ flex: 1 }} />
      {first && (
        <Text size="xs" c="var(--app-primary-strong)">
          New tasks from the board start here
        </Text>
      )}
      <ActionIcon variant="subtle" color="gray" size="sm" aria-label={`Remove ${chosen.name}`} onClick={onRemove}>
        <IconX size={13} />
      </ActionIcon>
    </Group>
  );
}

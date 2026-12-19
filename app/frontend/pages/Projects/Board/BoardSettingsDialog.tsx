import { DndContext, PointerSensor, closestCorners, useSensor, useSensors, type DragEndEvent } from '@dnd-kit/core';
import { SortableContext, arrayMove, verticalListSortingStrategy } from '@dnd-kit/sortable';
import { router } from '@inertiajs/react';
import { Box, Button, Group, Modal, Stack, Text, TextInput } from '@mantine/core';
import { IconAlertTriangle, IconPlus, IconTrash } from '@tabler/icons-react';
import { useEffect, useMemo, useRef, useState } from 'react';

import type Board from 'types/generated/Board';
import type BoardWorkflow from 'types/generated/BoardWorkflow';
import type ColumnWorkflowBinding from 'types/generated/ColumnWorkflowBinding';
import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { apiMutate, apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { budgetInputErrors, inputsToRow, rowToInputs } from 'shared/lib/budget';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import {
  apiV1ProjectColumnPath,
  apiV1ProjectColumnWorkflowBindingPath,
  apiV1ProjectKeyedBoardPath,
  companyProjectBoardByKeyPath,
  companyProjectTriggersPath,
  reorderApiV1ProjectColumnsPath,
} from 'shared/routes';

import { boardKeyError, boardNameError, keyInput } from './boardKey';
import styles from './BoardPage.module.css';
import { columnNameTaken, sameColumnName } from './boardText';
import { ColumnCombobox, type ColumnPick } from './ColumnCombobox';
import { DeleteBoardModal } from './DeleteBoardModal';
import { SortableColumnRow } from './SortableColumnRow';
import { jsonHeaders, type BoardLabel, type ColState, type Column, type ProjectColumn } from './types';

type Binding = NonNullable<Column['workflowBinding']>;

const NO_DEFAULTS: TaskBudgetDefault[] = [];
const NO_WORKFLOWS: BoardWorkflow[] = [];
const NO_PROJECT_COLUMNS: ProjectColumn[] = [];

const RELOADED_PROPS = ['board', 'boards', 'project_columns', 'columns', 'tasks', 'workflows', 'task_budget_defaults'];

const defaultOf = (binding: Binding | null, defaults: TaskBudgetDefault[]) =>
  defaults.find((row) => row.workflowId != null && row.workflowId === binding?.workflowId);

const toColState = (c: Column, defaults: TaskBudgetDefault[]): ColState => ({
  uid: `col-${c.id}`,
  id: c.id,
  name: c.name,
  purpose: c.purpose ?? '',
  budget: rowToInputs(defaultOf(c.workflowBinding, defaults)),
  removed: false,
});

interface Snapshot {
  name: string;
  key: string;
  cols: ColState[];
}

export function BoardSettingsDialog({
  opened,
  onClose,
  projectId,
  board,
  boards,
  projectColumns = NO_PROJECT_COLUMNS,
  columns: initialColumns,
  workflows = NO_WORKFLOWS,
  budgetDefaults = NO_DEFAULTS,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  board: Pick<Board, 'id' | 'key' | 'name' | 'version'>;
  boards: BoardLabel[];
  projectColumns?: ProjectColumn[];
  /** The board's columns, in its order. */
  columns: Column[];
  workflows?: BoardWorkflow[];
  budgetDefaults?: TaskBudgetDefault[];
}) {
  const multi = boards.length > 1;
  const otherBoards = useMemo(() => boards.filter((b) => b.key !== board.key), [boards, board.key]);

  const [saved, setSaved] = useState<Snapshot>({ name: board.name, key: board.key, cols: [] });
  const [name, setName] = useState(board.name);
  const [key, setKey] = useState(board.key);
  const [cols, setCols] = useState<ColState[]>([]);
  // Columns put on the board in this dialog, read from the server when picked.
  const [fetched, setFetched] = useState<Record<number, Column>>({});
  // Workflows added in this dialog: each is saved at once, so Cancel keeps it.
  const [bindings, setBindings] = useState<Record<number, Binding>>({});
  const [adding, setAdding] = useState(false);
  const [saving, setSaving] = useState(false);
  const [saveTried, setSaveTried] = useState(false);
  const [deleteOpen, setDeleteOpen] = useState(false);
  const nextUid = useRef(0);

  useEffect(() => {
    if (!opened) return;
    const snapshot = {
      name: board.name,
      key: board.key,
      cols: initialColumns.map((column) => toColState(column, budgetDefaults)),
    };
    setSaved(snapshot);
    setName(snapshot.name);
    setKey(snapshot.key);
    setCols(snapshot.cols);
    setFetched({});
    setBindings({});
    setAdding(false);
    setSaveTried(false);
    // Only a fresh open starts over: a live refresh of the board must not wipe what is being edited.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened]);

  const known = useMemo(() => {
    const byId: Record<number, Column> = { ...fetched };
    for (const column of initialColumns) byId[column.id] = column;
    return byId;
  }, [initialColumns, fetched]);

  const bindingOf = (id: number | null) => (id === null ? null : (bindings[id] ?? known[id]?.workflowBinding ?? null));

  const closeDialog = () => {
    onClose();
    if (Object.keys(bindings).length > 0) router.reload({ only: ['columns'] });
  };

  const requestClose = useUnsavedChanges({
    opened,
    dirty: JSON.stringify({ name, key, cols }) !== JSON.stringify(saved),
    // Deleting the board leaves the page on purpose: what is typed here goes with it.
    saving: saving || deleteOpen,
    onClose: closeDialog,
  });

  const nameError = multi ? boardNameError(name, otherBoards) : null;
  const keyError = multi ? boardKeyError(key, otherBoards) : null;

  // Checked here, before Save sends anything: the server takes the board and each column in separate
  // requests, so a refusal it finds would leave the save half done. A name an existing column holds
  // is refused even while that column is renamed in this dialog, as the server, renaming one at a time, would.
  const columnErrors = useMemo(() => {
    const holders = [
      ...projectColumns,
      ...Object.values(known).filter((k) => !projectColumns.some((p) => p.id === k.id)),
    ];
    const live = cols.filter((c) => !c.removed);
    const errors: Record<string, string> = {};
    for (const col of live) {
      const stored = col.id === null ? undefined : known[col.id];
      const typed = col.name.trim();
      if (stored && sameColumnName(typed, stored.name)) continue;
      if (!typed) {
        if (stored && saveTried) errors[col.uid] = 'Name is required.';
        continue;
      }
      const holder = holders.find((h) => h.id !== col.id && sameColumnName(h.name, typed));
      if (holder) errors[col.uid] = columnNameTaken(holder);
      else if (live.some((other) => other.uid !== col.uid && sameColumnName(other.name, typed)))
        errors[col.uid] = `Two columns here are named ${typed}. Pick another name.`;
    }
    return errors;
  }, [cols, known, projectColumns, saveTried]);

  const updateCol = (idx: number) => (field: 'name' | 'purpose' | 'budget', value: ColState[typeof field]) =>
    setCols((prev) => prev.map((c, i) => (i === idx ? { ...c, [field]: value } : c)));

  const toggleRemove = (idx: number) =>
    setCols((prev) =>
      prev[idx].id === null
        ? prev.filter((_, i) => i !== idx)
        : prev.map((c, i) => (i === idx ? { ...c, removed: !c.removed } : c)),
    );

  const addPicked = async (choice: ColumnPick) => {
    if (choice.kind === 'create') {
      nextUid.current += 1;
      const row: ColState = {
        uid: `new-${nextUid.current}`,
        id: null,
        name: choice.name,
        purpose: '',
        budget: rowToInputs(null),
        removed: false,
      };
      setCols((prev) => [...prev, row]);
      return;
    }
    const { id } = choice.column;
    if (cols.some((c) => c.id === id)) {
      setCols((prev) => prev.map((c) => (c.id === id ? { ...c, removed: false } : c)));
      return;
    }
    try {
      const column = known[id] ?? (await apiRequest<Column>(apiV1ProjectColumnPath(projectId, id)));
      setFetched((prev) => ({ ...prev, [id]: column }));
      setCols((prev) => [...prev, toColState(column, budgetDefaults)]);
    } catch (error) {
      notifyApiFailure(error, `${choice.column.name} was not added`);
    }
  };

  const addWorkflow = async (columnId: number, workflowId: number, triggerMode: 'auto' | 'manual') => {
    try {
      const created = await apiRequest<ColumnWorkflowBinding>(
        apiV1ProjectColumnWorkflowBindingPath(projectId, columnId),
        {
          method: 'POST',
          headers: jsonHeaders,
          body: JSON.stringify({ columnWorkflowBinding: { workflowId, triggerMode } }),
        },
      );
      setBindings((prev) => ({
        ...prev,
        [columnId]: {
          id: created.id,
          workflowId: created.workflowId,
          workflowName: created.workflowName ?? workflows.find((w) => w.id === workflowId)?.name ?? null,
          triggerMode: created.triggerMode,
          cooldownSeconds: created.cooldownSeconds,
        },
      }));
      return true;
    } catch (error) {
      notifyApiFailure(error, 'The workflow was not added');
      return false;
    }
  };

  const settingsSensors = useSensors(useSensor(PointerSensor, { activationConstraint: { distance: 5 } }));

  const handleColumnDragEnd = ({ active, over }: DragEndEvent) => {
    if (!over || active.id === over.id) return;
    setCols((prev) =>
      arrayMove(
        prev,
        prev.findIndex((c) => c.uid === active.id),
        prev.findIndex((c) => c.uid === over.id),
      ),
    );
  };

  const saveColumnEdits = async () => {
    for (const col of cols) {
      const orig = col.id === null || col.removed ? undefined : known[col.id];
      if (!orig || col.id === null) continue;
      const budgetChanged = JSON.stringify(toColState(orig, budgetDefaults).budget) !== JSON.stringify(col.budget);
      if (orig.name === col.name && (orig.purpose ?? '') === col.purpose && !budgetChanged) continue;
      try {
        await apiRequest(apiV1ProjectColumnPath(projectId, col.id), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({
            boardColumn: {
              name: col.name,
              purpose: col.purpose || null,
              ...(budgetChanged ? { budget: inputsToRow(col.budget) } : {}),
            },
          }),
        });
      } catch (error) {
        notifyApiFailure(error, `${orig.name} was not saved`);
        return false;
      }
    }
    return true;
  };

  const handleSave = async () => {
    // An invalid limit stops the save: it would otherwise be sent as no limit or another value.
    const badBudget = cols.some((c) => !c.removed && Object.keys(budgetInputErrors(c.budget)).length > 0);
    const blankName = cols.some((c) => !c.removed && c.id !== null && !c.name.trim());
    if (badBudget || nameError || keyError || blankName || Object.keys(columnErrors).length > 0) {
      setSaveTried(true);
      return;
    }
    setSaving(true);

    const kept = cols.filter((c) => !c.removed && (c.id !== null || c.name.trim()));
    const columnsChanged = JSON.stringify(kept.map((c) => c.id)) !== JSON.stringify(saved.cols.map((c) => c.id));
    const renamed = multi && (name.trim() !== board.name || key !== board.key);

    let updated: Board | null = null;
    if (columnsChanged || renamed) {
      try {
        updated = await apiRequest<Board>(apiV1ProjectKeyedBoardPath(projectId, board.key), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({
            version: board.version,
            ...(multi ? { name: name.trim(), key } : {}),
            ...(columnsChanged
              ? {
                  columnIds: kept.flatMap((c) => (c.id === null ? [] : [c.id])),
                  newColumns: kept
                    .filter((c) => c.id === null)
                    .map((c) => ({ name: c.name.trim(), purpose: c.purpose || null })),
                }
              : {}),
          }),
        });
      } catch (error) {
        notifyApiFailure(error, 'The board was not saved');
        setSaving(false);
        return;
      }

      // The server puts new columns after the board's others; the dialog may have them anywhere.
      const placed = updated.boardColumns ?? [];
      const order = kept.flatMap((c) => {
        const id = c.id ?? placed.find((p) => sameColumnName(p.name, c.name))?.id;
        return id === undefined ? [] : [id];
      });
      if (order.length === placed.length && order.some((id, i) => id !== placed[i].id)) {
        await apiMutate(reorderApiV1ProjectColumnsPath(projectId), {
          method: 'PATCH',
          headers: jsonHeaders,
          body: JSON.stringify({ board: updated.key, columnIds: order }),
        });
      }
    }

    // Columns save after the board: the board update is the one that refuses a stale dialog, and its
    // refusal must leave the columns unsaved too. Once the board is saved, the dialog closes on its new state.
    if (!(await saveColumnEdits()) && !updated) {
      setSaving(false);
      return;
    }

    if (updated && updated.key !== board.key) {
      router.visit(companyProjectBoardByKeyPath(projectId, updated.key));
    } else {
      router.reload({ only: RELOADED_PROPS });
    }
    onClose();
    setSaving(false);
  };

  const showErrors = saveTried || name !== saved.name || key !== saved.key;

  return (
    <>
      <Modal
        opened={opened}
        onClose={requestClose}
        title="Board settings"
        centered
        size="xl"
        styles={{
          content: { display: 'flex', flexDirection: 'column', maxHeight: '80vh' },
          body: { flex: 1, minHeight: 0, display: 'flex', flexDirection: 'column' },
        }}
      >
        <Box style={{ flex: 1, minHeight: 0, overflowY: 'auto', paddingRight: 4 }}>
          {multi && (
            <Box mb="md">
              <Group gap="sm" align="flex-start" wrap="nowrap">
                <TextInput
                  label="Name"
                  style={{ flex: 1 }}
                  value={name}
                  error={showErrors ? nameError : undefined}
                  onChange={(e) => setName(e.currentTarget.value)}
                />
                <TextInput
                  label="Key"
                  w={120}
                  maxLength={5}
                  value={key}
                  error={showErrors ? keyError : undefined}
                  styles={{ input: { fontFamily: 'var(--app-font-mono)' } }}
                  onChange={(e) => setKey(keyInput(e.currentTarget.value))}
                />
              </Group>
              {key !== board.key && !keyError && (
                <Text
                  size="xs"
                  c="var(--app-warning-fg)"
                  mt={6}
                  style={{ display: 'flex', alignItems: 'center', gap: 6 }}
                >
                  <IconAlertTriangle size={14} aria-hidden />
                  {`Links and agent instructions that name ${board.key} stop working.`}
                </Text>
              )}
            </Box>
          )}
          <Text size="sm" c="dimmed" mb="md">
            Drag to reorder, rename, or remove columns. Assign workflows to auto-trigger when tasks enter a column.
          </Text>
          <DndContext sensors={settingsSensors} collisionDetection={closestCorners} onDragEnd={handleColumnDragEnd}>
            <SortableContext items={cols.map((c) => c.uid)} strategy={verticalListSortingStrategy}>
              <Stack gap="md">
                {cols.map((col, idx) => {
                  const column = col.id === null ? undefined : known[col.id];
                  const binding = bindingOf(col.id);
                  return (
                    <SortableColumnRow
                      key={col.uid}
                      col={col}
                      savedName={column?.name ?? col.name}
                      nameError={columnErrors[col.uid]}
                      otherBoards={(column?.boards ?? []).filter((b) => b.key !== board.key)}
                      tasksCount={column?.tasksCount ?? 0}
                      binding={binding}
                      triggerHref={(b) => companyProjectTriggersPath(projectId, { edit: `column:${b.id}` })}
                      workflows={workflows}
                      updateCol={updateCol(idx)}
                      onToggleRemove={() => toggleRemove(idx)}
                      onAddWorkflow={(workflowId, mode) =>
                        col.id === null ? Promise.resolve(false) : addWorkflow(col.id, workflowId, mode)
                      }
                      budgetShared={
                        !!binding &&
                        cols.some(
                          (other, i) =>
                            i !== idx && !other.removed && bindingOf(other.id)?.workflowId === binding.workflowId,
                        )
                      }
                      submitted={saveTried}
                    />
                  );
                })}
              </Stack>
            </SortableContext>
          </DndContext>
          <Box mt="md" maw={460}>
            {adding ? (
              <ColumnCombobox
                autoFocus
                projectColumns={projectColumns}
                excludeIds={cols.flatMap((c) => (c.id === null || c.removed ? [] : [c.id]))}
                pendingNames={cols.filter((c) => c.id === null).map((c) => c.name)}
                boardName={multi ? name.trim() || board.name : 'New'}
                placeholder="Type to find a column or create one"
                onPick={(choice) => void addPicked(choice)}
              />
            ) : (
              <Button variant="outline" size="sm" leftSection={<IconPlus size={14} />} onClick={() => setAdding(true)}>
                Add column
              </Button>
            )}
          </Box>
          {multi && (
            <Box className={styles.dangerZone}>
              <Box style={{ flex: 1 }}>
                <Text size="sm" fw={600}>
                  Delete board
                </Text>
                <Text size="xs" c="var(--app-text-secondary)" mt={2}>
                  This removes the grouping only. Columns and tasks stay in the project. Nothing moves and nothing is
                  archived.
                </Text>
              </Box>
              <Button
                variant="outline"
                color="red"
                size="sm"
                leftSection={<IconTrash size={14} />}
                onClick={() => setDeleteOpen(true)}
              >
                Delete board
              </Button>
            </Box>
          )}
        </Box>
        <Group mt="md" justify="flex-end" gap="sm" style={{ flexShrink: 0 }}>
          <Button variant="outline" size="sm" onClick={requestClose}>
            Cancel
          </Button>
          <Button size="sm" loading={saving} onClick={() => void handleSave()}>
            Save
          </Button>
        </Group>
      </Modal>
      {multi && (
        <DeleteBoardModal
          opened={deleteOpen}
          onClose={() => setDeleteOpen(false)}
          projectId={projectId}
          board={board}
          boards={boards}
        />
      )}
    </>
  );
}

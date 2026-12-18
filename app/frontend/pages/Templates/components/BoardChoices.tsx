import { Card, Group, Radio, Stack, Text, TextInput, Title } from '@mantine/core';

import {
  andJoin,
  type BoardDraft,
  type BoardRef,
  keyInput,
  type PlanColumn,
  type TemplateBoard,
  type WorkflowConflict,
} from '../boardChoices';

interface Props {
  boards: TemplateBoard[];
  drafts: BoardDraft[];
  errors: { name: string | null; key: string | null }[];
  projectBoards: BoardRef[];
  columns: PlanColumn[];
  workflowConflicts: WorkflowConflict[];
  workflowChoice: Record<string, string>;
  onDraft: (boardKey: string, draft: Partial<BoardDraft>) => void;
  onNameChange: (boardKey: string, name: string) => void;
  onWorkflowChoice: (columnKey: string, choice: string) => void;
}

const choiceValue = (draft: BoardDraft) => {
  if (draft.action === 'merge') return draft.target ? `merge:${draft.target}` : '';
  return draft.action ?? '';
};

/** Where each template board goes in a project that already has boards, and which workflow a shared column keeps. */
export function BoardChoices({
  boards,
  drafts,
  errors,
  projectBoards,
  columns,
  workflowConflicts,
  workflowChoice,
  onDraft,
  onNameChange,
  onWorkflowChoice,
}: Props) {
  const columnName = (key: string) => columns.find((column) => column.key === key)?.name ?? key;
  const reused = columns.filter((column) => column.action === 'reuse').map((column) => column.name);

  return (
    <Card withBorder padding="lg" radius="md">
      <Stack gap="md">
        <Stack gap={4}>
          <Title order={2} size="h4">
            Boards
          </Title>
          {boards.length > 0 && (
            <Text size="sm" c="var(--app-text-secondary)">
              This project already has boards. Choose for each board of the template whether it becomes a board of its
              own or merges into one of yours; merging adds its new columns to the end of that board.
            </Text>
          )}
        </Stack>

        {boards.map((board, index) => {
          const draft = drafts[index];
          return (
            <Stack key={board.key} gap={8}>
              <Radio.Group
                label={`${board.name} (${board.key})`}
                description={board.columns.map(columnName).join(' → ')}
                value={choiceValue(draft)}
                onChange={(value) =>
                  onDraft(
                    board.key,
                    value === 'new'
                      ? { action: 'new', target: null }
                      : { action: 'merge', target: value.replace(/^merge:/, '') },
                  )
                }
              >
                <Group gap="lg" mt={8}>
                  <Radio value="new" label="New board" />
                  {projectBoards.map((target) => (
                    <Radio key={target.key} value={`merge:${target.key}`} label={`Merge into ${target.name}`} />
                  ))}
                </Group>
              </Radio.Group>
              {draft.action === 'new' && (
                <Group align="flex-start" gap="sm" wrap="nowrap">
                  <TextInput
                    label="Board name"
                    value={draft.name}
                    error={errors[index]?.name}
                    onChange={(event) => onNameChange(board.key, event.currentTarget.value)}
                    style={{ flex: 1 }}
                  />
                  <TextInput
                    label="Key"
                    value={draft.key}
                    error={errors[index]?.key}
                    onChange={(event) =>
                      onDraft(board.key, { key: keyInput(event.currentTarget.value), keyTouched: true })
                    }
                    w={140}
                  />
                </Group>
              )}
              {board.errors.length > 0 && draft.action !== 'new' && (
                <Text size="xs" c="var(--app-danger-fg)">
                  {board.errors.join(' ')}
                </Text>
              )}
            </Stack>
          );
        })}

        {reused.length > 0 && (
          <Text size="sm" c="var(--app-text-secondary)">
            {andJoin(reused)} already {reused.length === 1 ? 'exists' : 'exist'} in this project and will be shared.
          </Text>
        )}

        {workflowConflicts.map((conflict) => (
          <Radio.Group
            key={conflict.column}
            label={`${conflict.columnName} runs ${conflict.projectWorkflow.name}. Keep it, or use ${conflict.templateWorkflow}?`}
            description="A column runs one workflow. The one you don't keep stays in the project, on no column."
            value={workflowChoice[conflict.column] ?? ''}
            onChange={(value) => onWorkflowChoice(conflict.column, value)}
          >
            <Group gap="lg" mt={8}>
              <Radio value="project" label={`Keep ${conflict.projectWorkflow.name}`} />
              <Radio value="template" label={`Use ${conflict.templateWorkflow}`} />
            </Group>
          </Radio.Group>
        ))}
      </Stack>
    </Card>
  );
}

import { router } from '@inertiajs/react';
import { Box, Button, Card, Group, NumberInput, Select, Table, Text, Title } from '@mantine/core';
import { useState } from 'react';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companyWorkersProjectsPath } from 'shared/routes';
import { StatusBadge } from 'shared/ui';
import { ResourceTh } from 'shared/ui/ResourceTable';

import { PRIORITY_OPTIONS, priorityLabel } from './workerPriority';
import classes from './WorkersPage.module.css';

export interface ProjectWorkers {
  id: number;
  name: string;
  priority: string;
  guaranteedSessions: number | null;
  maxSessions: number | null;
  setBeforeSplit: boolean;
}

interface Row {
  priority: string;
  guaranteed: string;
  max: string;
}

type Field = keyof Row;

const asField = (value: number | null) => (value == null ? '' : String(value));
const WHOLE = /^[1-9]\d*$/;

const rowOf = (project: ProjectWorkers): Row => ({
  priority: project.priority,
  guaranteed: asField(project.guaranteedSessions),
  max: asField(project.maxSessions),
});

interface Props {
  projects: ProjectWorkers[];
  /** What the company may run; null when it has no limit. */
  workers: number | null;
  /** What a project with no Max at once of its own runs at most. */
  defaultMax: number;
  /** Every project's guarantee added up. */
  guaranteed: number;
  guaranteesPaused: boolean;
  canManage: boolean;
  /** Set while the company is on the free trial, which runs one worker whatever is set. */
  trialWorkers: number | null;
}

function Summary({ guaranteed, workers, paused }: { guaranteed: number; workers: number | null; paused: boolean }) {
  if (workers == null) {
    return (
      <Text size="xs" c="var(--app-text-secondary)">
        No worker limit: every project runs up to its own Max at once.
      </Text>
    );
  }
  if (paused) {
    return (
      <Text size="xs" c="var(--app-warning-fg)">
        {guaranteed} workers guaranteed, the company has {workers}: guarantees are paused.
      </Text>
    );
  }
  return (
    <Text size="xs" c="var(--app-text-secondary)">
      {guaranteed > 0
        ? `${guaranteed} ${guaranteed === 1 ? 'worker' : 'workers'} guaranteed, the rest shared.`
        : 'No worker is guaranteed: every project shares them.'}
    </Text>
  );
}

/**
 * How each project gets workers (docs/design/worker-priorities.md §4.1). A company
 * admin edits every row in place and saves them together.
 */
export function ProjectWorkersCard({
  projects,
  workers,
  defaultMax,
  guaranteed,
  guaranteesPaused,
  canManage,
  trialWorkers,
}: Props) {
  const [rows, setRows] = useState<Record<number, Row>>(() =>
    Object.fromEntries(projects.map((project) => [project.id, rowOf(project)])),
  );
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [saving, setSaving] = useState(false);
  const limitsFixed = trialWorkers != null;
  const unlimited = workers == null;
  const emptyMax = unlimited ? String(defaultMax) : 'All';

  const changed = projects.filter((project) => {
    const before = rowOf(project);
    const now = rows[project.id];
    return (Object.keys(before) as Field[]).some((field) => before[field] !== now[field]);
  });

  const set = (id: number, field: Field, value: string) => {
    setRows((current) => ({ ...current, [id]: { ...current[id], [field]: value } }));
    setErrors((current) => {
      const next = { ...current };
      delete next[`${id}.${field}`];
      return next;
    });
  };

  const save = () =>
    new Promise<boolean>((resolve) => {
      const refused: Record<string, string> = {};
      changed.forEach((project) => {
        (['guaranteed', 'max'] as const).forEach((field) => {
          const value = rows[project.id][field];
          if (value !== '' && !WHOLE.test(value))
            refused[`${project.id}.${field}`] = 'Must be a whole number greater than zero';
        });
      });
      if (Object.keys(refused).length > 0) {
        setErrors(refused);
        resolve(false);
        return;
      }

      setSaving(true);
      router.patch(
        companyWorkersProjectsPath(),
        { projects: changed.map((project) => ({ id: project.id, ...rows[project.id] })) },
        {
          preserveScroll: true,
          preserveState: true,
          onSuccess: () => resolve(true),
          onError: (serverErrors) => {
            setErrors(serverErrors);
            resolve(false);
          },
          onFinish: () => setSaving(false),
        },
      );
    });

  useUnsavedChanges({ dirty: changed.length > 0, saving, onSave: save });

  const numberInput = (
    project: ProjectWorkers,
    field: 'guaranteed' | 'max',
    label: string,
    placeholder: string,
    disabled: boolean,
  ) => (
    <NumberInput
      size="xs"
      styles={{ input: { width: 72 }, error: { maxWidth: 240 } }}
      hideControls
      min={1}
      allowDecimal={false}
      allowNegative={false}
      aria-label={`${label} for ${project.name}`}
      placeholder={placeholder}
      disabled={disabled}
      value={rows[project.id][field]}
      error={errors[`${project.id}.${field}`]}
      onChange={(value) => set(project.id, field, value === '' || value == null ? '' : String(value))}
    />
  );

  return (
    <Card withBorder padding={0} radius={10} component="section" aria-labelledby="project-workers-heading">
      <Box px={16} pt={14} pb={4}>
        <Title order={2} fz={16} fw={600} id="project-workers-heading">
          How projects get workers
        </Title>
        {unlimited ? (
          <Text size="xs" c="var(--app-text-tertiary)" mt={6} maw={720} lh={1.5}>
            Your company has no worker limit, so its projects never wait for each other: each runs up to its Max at
            once; empty means {defaultMax}. Priority and guaranteed workers decide only who gets a worker the company is
            short of, so they apply once the company has a worker limit.
          </Text>
        ) : (
          <Text size="xs" c="var(--app-text-tertiary)" mt={6} maw={720} lh={1.5}>
            Priority decides who gets a shared worker first. Guaranteed workers are kept for a project even while it is
            idle. Max at once caps a project; empty means all of the company&rsquo;s workers.
          </Text>
        )}
        {limitsFixed && (
          <Text size="xs" c="var(--app-text-tertiary)" mt={4} maw={720}>
            The free trial runs one worker, so guaranteed workers and a maximum can be set once a card is added.
          </Text>
        )}
      </Box>
      <Table.ScrollContainer minWidth={640}>
        <Table horizontalSpacing={14} verticalSpacing={11}>
          <Table.Thead>
            <Table.Tr>
              <ResourceTh>Project</ResourceTh>
              <ResourceTh>Priority</ResourceTh>
              <ResourceTh>Guaranteed workers</ResourceTh>
              <ResourceTh>Max at once</ResourceTh>
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {projects.map((project) => (
              <Table.Tr key={project.id}>
                <Table.Td className={classes.cell}>{project.name}</Table.Td>
                <Table.Td className={classes.cell}>
                  {canManage ? (
                    <Select
                      size="xs"
                      w={110}
                      aria-label={`Priority for ${project.name}`}
                      data={PRIORITY_OPTIONS}
                      allowDeselect={false}
                      disabled={unlimited}
                      value={rows[project.id].priority}
                      error={errors[`${project.id}.priority`]}
                      onChange={(value) => value && set(project.id, 'priority', value)}
                    />
                  ) : (
                    priorityLabel(project.priority)
                  )}
                </Table.Td>
                <Table.Td className={classes.cell}>
                  <Group gap={8} wrap="nowrap" align="center">
                    {canManage
                      ? numberInput(project, 'guaranteed', 'Guaranteed workers', 'None', limitsFixed || unlimited)
                      : (project.guaranteedSessions ?? 'None')}
                    {guaranteesPaused && project.guaranteedSessions != null && (
                      <StatusBadge tone="warning">Paused</StatusBadge>
                    )}
                  </Group>
                  {project.setBeforeSplit && (
                    <Text size="xs" c="var(--app-text-tertiary)" mt={6}>
                      Set before guarantees and Max were separate
                    </Text>
                  )}
                </Table.Td>
                <Table.Td className={classes.cell}>
                  {canManage
                    ? numberInput(project, 'max', 'Max at once', emptyMax, limitsFixed)
                    : (project.maxSessions ?? emptyMax)}
                </Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Table.ScrollContainer>
      <div className={classes.footer}>
        <div>
          <Summary guaranteed={guaranteed} workers={workers} paused={guaranteesPaused} />
          <Text size="xs" c="var(--app-text-tertiary)">
            Changes apply to sessions that start after them. A running session keeps its worker.
          </Text>
        </div>
        {canManage && (
          <Button size="xs" disabled={changed.length === 0} loading={saving} onClick={() => void save()}>
            Save changes
          </Button>
        )}
      </div>
    </Card>
  );
}

import { router } from '@inertiajs/react';
import { Button, Group, Modal, Select, Stack, Text } from '@mantine/core';
import { useForm } from '@mantine/form';
import { zod4Resolver as zodResolver } from 'mantine-form-zod-resolver';
import { useState } from 'react';
import { z } from 'zod';

import { companyWorkersProjectPath } from 'shared/routes';
import { WorkerLimitsFields } from 'shared/ui';

export interface ProjectWorkers {
  id: number;
  name: string;
  priority: string;
  guaranteedSessions: number | null;
  maxSessions: number | null;
  setBeforeSplit: boolean;
}

export const PRIORITY_OPTIONS = [
  { value: 'high', label: 'High' },
  { value: 'normal', label: 'Normal' },
  { value: 'low', label: 'Low' },
];

const workerCount = z
  .string()
  .refine((v) => v === '' || /^[1-9]\d*$/.test(v), 'Must be a whole number greater than zero');

const schema = z.object({
  priority: z.enum(['high', 'normal', 'low']),
  guaranteed: workerCount,
  max: workerCount,
});

interface Props {
  project: ProjectWorkers | null;
  /** What the company may run; what a project with no maximum of its own runs at most. */
  workers: number | null;
  /** Set while the company is on the free trial, which runs one worker whatever is set. */
  trialWorkers: number | null;
  onClose: () => void;
}

const asField = (value: number | null) => (value == null ? '' : String(value));

function EditForm({ project, workers, trialWorkers, onClose }: Props & { project: ProjectWorkers }) {
  const [saving, setSaving] = useState(false);
  const form = useForm({
    initialValues: {
      priority: project.priority,
      guaranteed: asField(project.guaranteedSessions),
      max: asField(project.maxSessions),
    },
    validate: zodResolver(schema),
  });

  const submit = (values: typeof form.values) => {
    setSaving(true);
    router.patch(
      companyWorkersProjectPath(project.id),
      { workerSettings: values },
      {
        preserveScroll: true,
        preserveState: true,
        onSuccess: onClose,
        onError: (errors) => form.setErrors(errors),
        onFinish: () => setSaving(false),
      },
    );
  };

  return (
    <form onSubmit={form.onSubmit(submit)}>
      <Stack>
        <Select
          label="Priority"
          description="Which project gets a shared worker first when several wait. A long wait still beats priority, so a Low project is never held back for long."
          data={PRIORITY_OPTIONS}
          allowDeselect={false}
          {...form.getInputProps('priority')}
        />
        {trialWorkers == null ? (
          <WorkerLimitsFields
            guaranteed={form.values.guaranteed}
            max={form.values.max}
            defaultCap={workers}
            setBeforeSplit={project.setBeforeSplit}
            errors={{ guaranteed: form.errors.guaranteed as string, max: form.errors.max as string }}
            onChange={(field, value) => form.setFieldValue(field, value)}
          />
        ) : (
          <Text size="sm" c="dimmed">
            The free trial runs one worker, so guaranteed workers and a maximum can be set once a card is added.
          </Text>
        )}
        <Text size="xs" c="dimmed">
          Changes apply to sessions that start after them. A running session keeps its worker.
        </Text>
        <Group justify="flex-end">
          <Button variant="default" onClick={onClose}>
            Cancel
          </Button>
          <Button type="submit" loading={saving}>
            Save
          </Button>
        </Group>
      </Stack>
    </form>
  );
}

/** How one project gets workers, for a company admin (docs/design/worker-priorities.md §4.1). */
export function EditProjectWorkersModal({ project, ...props }: Props) {
  return (
    <Modal opened={project != null} onClose={props.onClose} title={project && `How ${project.name} gets workers`}>
      {project && <EditForm key={project.id} project={project} {...props} />}
    </Modal>
  );
}

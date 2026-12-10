import type { FormDataConvertible } from '@inertiajs/core';
import { Head, router, usePage } from '@inertiajs/react';
import {
  Box,
  Button,
  Card,
  CopyButton,
  Divider,
  Group,
  Modal,
  NumberInput,
  Select,
  Stack,
  Switch,
  Text,
  TextInput,
  Textarea,
  Tooltip,
} from '@mantine/core';
import { useForm } from '@mantine/form';
import { modals } from '@mantine/modals';
import { notifications } from '@mantine/notifications';
import {
  IconAdjustments,
  IconAlertTriangle,
  IconArchive,
  IconCheck,
  IconCopy,
  IconCrown,
  IconInfoCircle,
  IconLock,
  IconTrash,
  IconWorldWww,
} from '@tabler/icons-react';
import { zod4Resolver as zodResolver } from 'mantine-form-zod-resolver';
import { useState } from 'react';
import { z } from 'zod';

import type TaskBudgetDefault from 'types/generated/TaskBudgetDefault';

import { budgetInputErrors, inputsToRow, rowToInputs } from 'shared/lib/budget';
import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companyProjectPath, companyProjectSettingsPath, companyProjectsPath } from 'shared/routes';
import { ReservationsPausedAlert } from 'shared/ui';
import { BudgetLimitFields } from 'shared/ui/BudgetLimitFields';
import { HelpTip } from 'shared/ui/HelpTip';

import { NO_OWNERSHIP_TRANSFER, type Ownership } from '../ownership';
import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';
import { TransferOwnershipModal } from '../TransferOwnershipModal';

import { ProjectWorkersSection } from './ProjectWorkersSection';
import classes from './SettingsPage.module.css';

const LANGUAGE_OPTIONS = [
  { value: 'en', label: 'English' },
  { value: 'ru', label: 'Russian' },
  { value: 'es', label: 'Spanish' },
  { value: 'de', label: 'German' },
  { value: 'fr', label: 'French' },
  { value: 'ja', label: 'Japanese' },
  { value: 'zh', label: 'Chinese' },
  { value: 'pt', label: 'Portuguese' },
  { value: 'it', label: 'Italian' },
  { value: 'pl', label: 'Polish' },
  { value: 'uk', label: 'Ukrainian' },
];

const STATUS_CONFIG: Record<string, { label: string; chipClass: string; dotClass: string }> = {
  active: { label: 'Active', chipClass: 'statusChipOk', dotClass: 'statusDotOk' },
  paused: { label: 'Paused', chipClass: 'statusChipPaused', dotClass: 'statusDotPaused' },
  archived: { label: 'Archived', chipClass: 'statusChipDefault', dotClass: 'statusDotDefault' },
};

const workerCount = z
  .string()
  .optional()
  .refine((v) => !v || /^[1-9]\d*$/.test(v), 'Must be a whole number greater than zero');

const schema = z.object({
  name: z.string().min(1, 'Name is required').max(100),
  description: z.string().max(500).optional(),
  preferredArtifactsLanguage: z.string(),
  // Empty means "no number of my own" — the project falls back to the default.
  // The budget arithmetic is the server's to judge.
  concurrency: workerCount,
});

interface ProjectSettings {
  id: number;
  name: string;
  description: string | null;
  slug: string;
  state: string;
  preferredArtifactsLanguage: string;
  createdAt: string;
  updatedAt: string;
  ownerName: string;
  ownerEmail: string;
  canDelete: boolean;
  interactivePagesEnabled: boolean;
  interactivePagesAvailable: boolean;
}

interface ConcurrencyAllocation {
  name: string;
  guaranteedSessions?: number | null;
  maxSessions: number | null;
}

interface Concurrency {
  maxSessions: number | null;
  guaranteedSessions?: number | null;
  /** What the project runs at most with no maximum of its own. */
  defaultCap?: number;
  /** A reservation saved before the two numbers were separate, kept as both. */
  setBeforeSplit?: boolean;
  canManage: boolean;
  /**
   * Where we host, a company admin sets the project's priority, guarantee and maximum
   * on the company's Workers page, and this page shows them; otherwise one number is both.
   */
  split?: boolean;
  workerPriority?: string;
  /** Which of the project's waiting sessions gets the next worker it receives (where we host). */
  queueOrder?: string;
  canSetQueueOrder?: boolean;
  /** How long a session waits before it goes ahead of the project's order. */
  overdueMinutes?: number;
  default: number;
  /** The company's own limit, shared by its projects, or null when it has none. */
  companyLimit: number | null;
  /** The most this project could be set to right now; null when there is no limit. */
  available: number | null;
  allocations: ConcurrencyAllocation[];
  /** What the company runs on the free trial, where nothing can be reserved; absent otherwise. */
  trialWorkers?: number | null;
  /** The company's projects reserve more than it may run, so no reservation is kept. */
  reservationsPaused?: boolean;
  /** Every project's reservation added up, this one's included. */
  reservedByAll?: number;
  /** What the company may run right now: its limit under a trial or a spent allowance. */
  effectiveLimit?: number | null;
}

interface Props {
  project: ProjectSettings;
  concurrency: Concurrency;
  taskBudgetDefaults?: TaskBudgetDefault[];
  ownership?: Ownership;
}

function avatarInitials(name: string): string {
  return name
    .split(' ')
    .map((w) => w[0])
    .join('')
    .slice(0, 2)
    .toUpperCase();
}

const SettingsPage = () => {
  const {
    project,
    concurrency,
    taskBudgetDefaults = [],
    ownership = NO_OWNERSHIP_TRANSFER,
  } = usePage<{ props: Props }>().props as unknown as Props;
  const budgetsEnabled = useFeatureFlag('taskBudgets');
  const pageErrors = (usePage().props as unknown as { errors?: Record<string, string> }).errors;

  const form = useForm({
    initialValues: {
      name: project.name,
      description: project.description || '',
      preferredArtifactsLanguage: project.preferredArtifactsLanguage || 'en',
      concurrency: concurrency.maxSessions != null ? String(concurrency.maxSessions) : '',
      taskBudgets: rowToInputs(taskBudgetDefaults.find((row) => row.workflowId == null)),
    },
    validate: (values) => ({
      ...zodResolver(schema)(values),
      ...(budgetsEnabled
        ? Object.fromEntries(
            Object.entries(budgetInputErrors(values.taskBudgets)).map(([measure, error]) => [
              `taskBudgets.${measure}`,
              error,
            ]),
          )
        : {}),
    }),
  });
  const [saveTried, setSaveTried] = useState(false);

  const [saved, setSaved] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);

  const handleSubmit = (values: typeof form.values) =>
    new Promise<boolean>((resolve) => {
      setIsSubmitting(true);
      router.patch(
        companyProjectSettingsPath(project.id),
        {
          project: {
            name: values.name.trim(),
            description: values.description.trim(),
            preferredArtifactsLanguage: values.preferredArtifactsLanguage,
          },
          // Sent only when this person may set it: the key's presence is what tells
          // the server a limit was submitted at all, and an empty one clears it.
          ...(concurrency.canManage && !concurrency.split ? { concurrency: values.concurrency.trim() } : {}),
          ...(budgetsEnabled ? { taskBudgetDefault: inputsToRow(values.taskBudgets) } : {}),
        } as Record<string, FormDataConvertible>,
        {
          preserveScroll: true,
          onSuccess: () => {
            setIsSubmitting(false);
            form.resetDirty();
            setSaved(true);
            notifications.show({ message: 'Project settings saved', color: 'green' });
            resolve(true);
          },
          onError: () => {
            setIsSubmitting(false);
            notifications.show({ message: 'Failed to save settings', color: 'red' });
          },
          onFinish: () => resolve(false),
        },
      );
    });

  useUnsavedChanges({
    dirty: form.isDirty(),
    saving: isSubmitting,
    onSave: form.isValid() ? () => handleSubmit(form.getValues()) : undefined,
  });

  const handleArchive = () => {
    modals.openConfirmModal({
      title: 'Archive Project',
      children: (
        <Text size="sm">
          Are you sure you want to archive <b>{project.name}</b>? The project will be hidden from the sidebar but its
          data will be preserved. You can restore it later.
        </Text>
      ),
      labels: { confirm: 'Archive', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: () => {
        router.patch(
          companyProjectSettingsPath(project.id),
          {
            project: { state: 'archived' },
          } as Record<string, FormDataConvertible>,
          {
            onSuccess: () => {
              notifications.show({ message: 'Project archived', color: 'red' });
              router.visit(companyProjectsPath());
            },
            onError: () => {
              notifications.show({ message: 'Failed to archive project', color: 'red' });
            },
          },
        );
      },
    });
  };

  const [transferOpen, setTransferOpen] = useState(false);
  const [deleteOpen, setDeleteOpen] = useState(false);
  const [deleteConfirmText, setDeleteConfirmText] = useState('');

  const handleDelete = () => setDeleteOpen(true);

  const confirmDelete = () => {
    router.delete(companyProjectPath(project.id), {
      onSuccess: () => {
        notifications.show({ message: 'Project deleted', color: 'red' });
        router.visit(companyProjectsPath());
      },
      onError: () => {
        notifications.show({ message: 'Failed to delete project', color: 'red' });
      },
    });
  };

  const stateConfig = STATUS_CONFIG[project.state] ?? {
    label: project.state,
    chipClass: 'statusChipDefault',
    dotClass: 'statusDotDefault',
  };

  return (
    <>
      <Head title={`Settings — ${project.name}`} />

      <Box mb={24}>
        <Text className={classes.pageTitle}>Project Settings</Text>
        <Text className={classes.pageSubtitle}>Manage project configuration and preferences</Text>
      </Box>

      <div className={classes.grid2}>
        {/* LEFT COLUMN: General (editable), and where we host the project's workers */}
        <div className={classes.colSide}>
          <Card p={22} withBorder radius={8}>
            <div className={classes.secLabel}>
              <IconAdjustments size={14} className={classes.secLabelIcon} />
              General
            </div>

            <form onSubmit={form.onSubmit(handleSubmit, () => setSaveTried(true))}>
              <Stack gap="md">
                <TextInput
                  label="Project Name"
                  placeholder="Enter project name"
                  {...form.getInputProps('name')}
                  onChange={(e) => {
                    form.getInputProps('name').onChange(e);
                    setSaved(false);
                  }}
                />

                <Textarea
                  label="Description"
                  placeholder="Enter project description"
                  minRows={3}
                  {...form.getInputProps('description')}
                  onChange={(e) => {
                    form.getInputProps('description').onChange(e);
                    setSaved(false);
                  }}
                />

                <Box>
                  <Text size="sm" fw={500} mb={4}>
                    Artifacts Language
                  </Text>
                  <Text size="xs" c="dimmed" mb={6}>
                    Language AI agents use when generating artifacts and summaries
                  </Text>
                  <Select
                    data={LANGUAGE_OPTIONS}
                    {...form.getInputProps('preferredArtifactsLanguage')}
                    onChange={(v) => {
                      form.getInputProps('preferredArtifactsLanguage').onChange(v);
                      setSaved(false);
                    }}
                  />
                </Box>

                {!concurrency.split && (
                  <Box>
                    {concurrency.canManage ? (
                      <NumberInput
                        label="Reserved workers"
                        description={`A reservation: this project can always run this many sessions at once, one per worker, and nothing else may occupy them. Leave empty to share the company's unreserved workers instead, up to ${concurrency.default} at a time.`}
                        min={1}
                        allowDecimal={false}
                        allowNegative={false}
                        placeholder={`Default (${concurrency.default})`}
                        value={form.values.concurrency}
                        error={form.errors.concurrency || pageErrors?.concurrency}
                        onChange={(v) => {
                          form.setFieldValue('concurrency', v === '' || v == null ? '' : String(v));
                          setSaved(false);
                        }}
                      />
                    ) : concurrency.trialWorkers != null ? (
                      <>
                        <Text size="sm" fw={500} mb={4}>
                          Reserved workers
                        </Text>
                        <Text size="sm">
                          {concurrency.trialWorkers}
                          <Text span size="xs" c="dimmed" ml={6}>
                            the company&rsquo;s one worker until a card is added — then choose how many
                          </Text>
                        </Text>
                      </>
                    ) : (
                      <>
                        <Text size="sm" fw={500} mb={4}>
                          Reserved workers
                        </Text>
                        <Text size="sm">
                          {concurrency.maxSessions ?? concurrency.default}
                          <Text span size="xs" c="dimmed" ml={6}>
                            {concurrency.maxSessions == null ? 'from the shared pool — ' : 'reserved — '}
                            only a company admin can change this
                          </Text>
                        </Text>
                      </>
                    )}

                    {concurrency.reservationsPaused && concurrency.effectiveLimit != null && (
                      <Box mt={8}>
                        <ReservationsPausedAlert
                          reserved={concurrency.reservedByAll ?? 0}
                          workers={concurrency.effectiveLimit}
                          split={false}
                        />
                      </Box>
                    )}

                    {concurrency.companyLimit != null && concurrency.trialWorkers == null && (
                      <Box mt={8}>
                        {!concurrency.reservationsPaused && (
                          <Text size="xs" c="dimmed">
                            {`${concurrency.available} of the company’s ${concurrency.companyLimit} is unreserved — shared by every project that has no limit of its own.`}
                          </Text>
                        )}
                        {concurrency.allocations.length > 0 && (
                          <Text size="xs" c="dimmed">
                            Reserved:{' '}
                            {concurrency.allocations
                              .map((a) => `${a.name} ${a.guaranteedSessions ?? a.maxSessions}`)
                              .join(', ')}
                          </Text>
                        )}
                      </Box>
                    )}
                  </Box>
                )}

                {budgetsEnabled && (
                  <Box>
                    <Group gap={4} mb="xs">
                      <Text size="sm" fw={500}>
                        Default task budget
                      </Text>
                      <HelpTip
                        label="Caps what one task may spend across all its runs. Once a limit is used up, no new run of the task starts. Every task of the project inherits it and counts its whole history, so a limit added now can stop old tasks at their next run. Tokens count only runtimes that report tokens. A blank field means no limit."
                        ariaLabel="About the default task budget"
                      />
                    </Group>
                    <BudgetLimitFields
                      values={form.values.taskBudgets}
                      submitted={saveTried}
                      onChange={(measure, value) => form.setFieldValue(`taskBudgets.${measure}`, value)}
                    />
                    {pageErrors?.taskBudgets && (
                      <Text size="xs" c="red" mt={4}>
                        {pageErrors.taskBudgets}
                      </Text>
                    )}
                  </Box>
                )}

                <div className={classes.saveRow}>
                  {saved && (
                    <span className={classes.savedChip}>
                      <IconCheck size={12} /> Saved
                    </span>
                  )}
                  <Button
                    type="submit"
                    size="compact-sm"
                    disabled={!form.isDirty() || !form.values.name.trim() || isSubmitting}
                    loading={isSubmitting}
                  >
                    Save Changes
                  </Button>
                </div>
              </Stack>
            </form>
          </Card>
          {concurrency.split && <ProjectWorkersSection projectId={project.id} concurrency={concurrency} />}
        </div>

        {/* RIGHT COLUMN: Details + Danger Zone */}
        <div className={classes.colSide}>
          {/* Details (read-only) */}
          <Card p={22} withBorder radius={8}>
            <div className={classes.secLabel}>
              <IconInfoCircle size={14} className={classes.secLabelIcon} />
              Details
            </div>

            <div className={classes.metaGrid}>
              <Box>
                <Text className={classes.metaKey}>Status</Text>
                <span className={classes[stateConfig.chipClass]}>
                  <span className={classes[stateConfig.dotClass]} />
                  {stateConfig.label}
                </span>
              </Box>

              <Box>
                <Text className={classes.metaKey}>Created</Text>
                <Text size="sm">
                  {new Date(project.createdAt).toLocaleDateString('en-US', {
                    year: 'numeric',
                    month: 'long',
                    day: 'numeric',
                  })}
                </Text>
              </Box>

              <Box>
                <Group justify="space-between" gap="xs" mb={6}>
                  <Text className={classes.metaKey} mb={0}>
                    Owner
                  </Text>
                  {ownership.canTransfer && (
                    <Button
                      variant="subtle"
                      size="compact-xs"
                      leftSection={<IconCrown size={12} />}
                      onClick={() => setTransferOpen(true)}
                    >
                      Transfer
                    </Button>
                  )}
                </Group>
                <Group gap="sm">
                  <Box className={classes.ownerAvatar} bg="var(--app-action-selected)" c="var(--app-primary)">
                    {avatarInitials(project.ownerName)}
                  </Box>
                  <Box>
                    <Text size="sm" lh={1.3}>
                      {project.ownerName}
                    </Text>
                    <Text size="xs" c="dimmed" lh={1.3}>
                      {project.ownerEmail}
                    </Text>
                  </Box>
                </Group>
              </Box>

              <Box>
                <Text className={classes.metaKey}>
                  Slug <IconLock size={11} color="var(--mantine-color-dimmed)" />
                </Text>
                <Group gap="xs">
                  <Text size="sm" style={{ fontFamily: 'var(--app-font-mono)' }}>
                    {project.slug}
                  </Text>
                  <CopyButton value={project.slug}>
                    {({ copied, copy }) => (
                      <Tooltip label={copied ? 'Copied' : 'Copy slug'}>
                        <Button variant="subtle" size="compact-xs" p={4} onClick={copy}>
                          {copied ? <IconCheck size={14} /> : <IconCopy size={14} />}
                        </Button>
                      </Tooltip>
                    )}
                  </CopyButton>
                </Group>
              </Box>
            </div>
          </Card>

          <Card p={22} withBorder radius={8}>
            <div className={classes.secLabel}>
              <IconWorldWww size={14} className={classes.secLabelIcon} />
              Interactive pages
            </div>
            <Switch
              label="Allow pages in this project"
              description={
                project.interactivePagesAvailable
                  ? 'Steps and people can publish pages behind a password, with chat and reviews.'
                  : 'This installation has no pages domain, so pages stay off.'
              }
              checked={project.interactivePagesEnabled}
              disabled={!project.interactivePagesAvailable && !project.interactivePagesEnabled}
              onChange={(event) =>
                router.patch(
                  companyProjectSettingsPath(project.id),
                  { project: { interactive_pages_enabled: event.currentTarget.checked } },
                  { preserveScroll: true },
                )
              }
            />
          </Card>

          {/* Danger Zone */}
          <Card p={22} className={classes.dangerCard}>
            <div className={classes.secLabelDanger}>
              <IconAlertTriangle size={14} className={classes.secLabelDangerIcon} />
              Danger Zone
            </div>

            <Stack gap="lg">
              <div className={classes.dangerRow}>
                <Box>
                  <Text size="sm" fw={500}>
                    Archive this project
                  </Text>
                  <Text size="xs" c="dimmed">
                    Hide from the sidebar and prevent new sessions. Data will be preserved.
                  </Text>
                </Box>
                <Button
                  variant="outline"
                  color="red"
                  size="compact-sm"
                  leftSection={<IconArchive size={14} />}
                  onClick={handleArchive}
                  style={{ flexShrink: 0 }}
                >
                  Archive
                </Button>
              </div>

              {project.canDelete && (
                <>
                  <Divider color="red.9" />

                  <div className={classes.dangerRow}>
                    <Box>
                      <Text size="sm" fw={500}>
                        Delete this project
                      </Text>
                      <Text size="xs" c="dimmed">
                        Permanently remove this project and all of its data. This action cannot be undone.
                      </Text>
                    </Box>
                    <Button
                      variant="outline"
                      color="red"
                      size="compact-sm"
                      leftSection={<IconTrash size={14} />}
                      onClick={handleDelete}
                      style={{ flexShrink: 0 }}
                    >
                      Delete
                    </Button>
                  </div>
                </>
              )}
            </Stack>
          </Card>
        </div>
      </div>

      {transferOpen && (
        <TransferOwnershipModal
          onClose={() => setTransferOpen(false)}
          projectId={project.id}
          projectName={project.name}
          ownerName={project.ownerName}
          candidates={ownership.candidates}
        />
      )}

      <Modal
        opened={deleteOpen}
        onClose={() => {
          setDeleteOpen(false);
          setDeleteConfirmText('');
        }}
        title={
          <Text fw={600} c="var(--app-danger-fg)">
            Delete project
          </Text>
        }
        centered
      >
        <Stack gap="md">
          <Text size="sm">
            This permanently deletes <b>{project.name}</b> and everything in it — sessions, assets, workflows and
            workflow runs. It cannot be undone.
          </Text>
          <Box>
            <Text size="sm" fw={500} mb={6}>
              To confirm, type the project name:
            </Text>
            <Text size="sm" c="dimmed" mb={8}>
              <code>{project.name}</code>
            </Text>
            <TextInput
              label="Project name"
              value={deleteConfirmText}
              onChange={(e) => setDeleteConfirmText(e.currentTarget.value)}
              placeholder={project.name}
              autoComplete="off"
            />
          </Box>
          <Group justify="flex-end" gap="sm">
            <Button
              variant="default"
              onClick={() => {
                setDeleteOpen(false);
                setDeleteConfirmText('');
              }}
            >
              Cancel
            </Button>
            <Button
              color="red"
              disabled={deleteConfirmText.toLowerCase() !== project.name.toLowerCase()}
              onClick={confirmDelete}
            >
              Delete project
            </Button>
          </Group>
        </Stack>
      </Modal>
    </>
  );
};

setPageLayout(SettingsPage, persistentProjectLayout);

export default SettingsPage;

import type { FormDataConvertible } from '@inertiajs/core';
import { router } from '@inertiajs/react';
import {
  Alert,
  Button,
  Group,
  Modal,
  NumberInput,
  Radio,
  Select,
  Stack,
  Stepper,
  Switch,
  Text,
  TextInput,
} from '@mantine/core';
import { IconAlertCircle } from '@tabler/icons-react';
import { useEffect, useMemo, useState } from 'react';

import type { IntegrationPicker, Runner } from '@/types/generated';

import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';

import { FieldLabel } from './FieldLabel';
import {
  ACKNOWLEDGED_MOUNTS_PATH,
  acknowledgedMounts,
  AGENT_SUDO_PATH,
  configForSubmit,
  errorMessages,
  executionMode,
  hostAgentSudo,
  setAt,
  toContainerConfig,
  toHostConfig,
  humanize,
  pathKey,
  placeConfigErrors,
  schemaAt,
  writableHostMounts,
  type RunnerConfig,
  type RunnerPaths,
  type RunnerTypeOption,
} from './runnerConfig';
import {
  CODER_POLICY_CHANGE_NOTE,
  CODER_POLICY_NOTES,
  CODER_COST_NOTE,
  CODER_INTEGRATION_NOTES,
  DEFAULT_REUSE_POLICY,
  EXECUTION_MODE_COPY,
  EXECUTION_MODE_LOCKED_NOTE,
  HOST_GUARANTEE_NOTES,
  HOST_IMAGE_OVERRIDE_NOTE,
  HOST_SUDO_COPY,
  REUSE_POLICIES,
  REUSE_POLICY_COPY,
  RUNNER_TYPE_COPY,
  runnerTypeTitle,
  SCRUB_FORM_NOTES,
} from './runnerCopy';
import { SchemaFields } from './SchemaFields';

type Step = 'type' | 'config' | 'limits';

const STEP_LABELS: Record<Step, string> = { type: 'Type', config: 'Configuration', limits: 'Limits' };

interface FormErrors {
  /** Per field: `name`, `max_concurrency`, `reuse_policy`, `runner_type`, or a config path. */
  fields: Record<string, string[]>;
  /** Messages that belong to no field, shown above the form. */
  general: string[];
}

const NO_ERRORS: FormErrors = { fields: {}, general: [] };

// The server's attributes, by the step whose fields show them. Inertia may hand them over
// camelized, so both spellings are read.
const ATTRIBUTE_STEPS: { attribute: string; camel: string; step: Step }[] = [
  { attribute: 'runner_type', camel: 'runnerType', step: 'type' },
  { attribute: 'reuse_policy', camel: 'reusePolicy', step: 'config' },
  { attribute: 'integration', camel: 'integration', step: 'config' },
  { attribute: 'name', camel: 'name', step: 'limits' },
  { attribute: 'max_concurrency', camel: 'maxConcurrency', step: 'limits' },
  { attribute: 'max_environments', camel: 'maxEnvironments', step: 'limits' },
];

interface RunnerFormModalProps {
  opened: boolean;
  onClose: () => void;
  runnerTypes: RunnerTypeOption[];
  paths: RunnerPaths;
  /** The runner to edit. Without one the form creates a runner, starting from the type. */
  runner?: Runner | null;
  /** The Coder integrations a runner of this scope may be created on (DESIGN.md §2.6). */
  integrations?: IntegrationPicker[];
}

interface Draft {
  runnerType: string | null;
  config: RunnerConfig;
  name: string;
  maxConcurrency: number | '';
  maxEnvironments: number | '';
  reusePolicy: Runner['reusePolicy'] | null;
  /** A `coder` runner's integration, chosen on create and never changed (runner-coder.md §7.1). */
  integrationId: number | null;
}

const draftFor = (runner?: Runner | null): Draft => ({
  runnerType: runner?.runnerType ?? null,
  config: runner?.config ?? {},
  name: runner?.name ?? '',
  maxConcurrency: runner?.maxConcurrency ?? 1,
  maxEnvironments: runner?.maxEnvironments ?? '',
  // On create an untouched policy is not sent: the server defaults it by type.
  reusePolicy: runner?.reusePolicy ?? null,
  integrationId: runner?.integrationId ?? null,
});

const USES_INTEGRATION = 'coder';
/** In host mode the form shows the image override and nothing else of `container` (§3.1). */
const HOST_CONTAINER_COPY = {
  container: {
    label: 'Support container',
    description: HOST_IMAGE_OVERRIDE_NOTE,
  },
};
/** The two keys of host mode, which the form renders itself (§3.1). */
const HOST_KEYS = new Set(['execution_mode', 'host']);
/** The policy notes without CODER_POLICY_CHANGE_NOTE, which stays on the form. */
const CODER_POLICY_HINT = CODER_POLICY_NOTES.filter((note) => note !== CODER_POLICY_CHANGE_NOTE).join(' ');
/** The integration notes without the cost one, which stays on the form (CODER_COST_NOTE). */
const CODER_INTEGRATION_HINT = CODER_INTEGRATION_NOTES.filter((note) => note !== CODER_COST_NOTE).join(' ');
/**
 * The choice of integration is permanent after create, so two integrations never read alike: the
 * name is followed by the machine prefix of the workspaces it makes, or "no prefix" for an older
 * integration that has none.
 */
const integrationLabel = (integration: IntegrationPicker) =>
  `${integration.name} · ${integration.machinePrefix ?? 'no prefix'}${integration.host ? ` (${integration.host})` : ''}${integration.companyWide ? ', company-wide' : ''}`;

export function RunnerFormModal({
  opened,
  onClose,
  runnerTypes,
  paths,
  runner,
  integrations = [],
}: RunnerFormModalProps) {
  const editing = !!runner;
  const hostFlag = useFeatureFlag('externalRunnersHost');
  const steps: Step[] = editing ? ['config', 'limits'] : ['type', 'config', 'limits'];
  const [active, setActive] = useState(0);
  const [draft, setDraft] = useState<Draft>(() => draftFor(runner));
  const [errors, setErrors] = useState<FormErrors>(NO_ERRORS);
  const [submitting, setSubmitting] = useState(false);

  // Only on opening: a refused save re-renders the page with a new `runner` object, and the
  // form has to keep what was entered and the errors it got back.
  useEffect(() => {
    if (opened) {
      setActive(0);
      setDraft(draftFor(runner));
      setErrors(NO_ERRORS);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opened]);

  const option = runnerTypes.find((t) => t.runnerType === draft.runnerType);
  const schema = useMemo(() => option?.configSchema ?? {}, [option]);
  const provisionable = option?.capabilities.provisionable ?? false;
  const usesIntegration = draft.runnerType === USES_INTEGRATION;
  // A type that needs an integration is offered where there is one to choose (runner-coder.md §12).
  const offeredTypes = runnerTypes.filter((t) => t.runnerType !== USES_INTEGRATION || integrations.length > 0);
  const integrationHidden = !editing && offeredTypes.length < runnerTypes.length;
  // Only a `coder` runner has a mode. The flag hides the option of a new runner and nothing else:
  // a runner that is already a host runner shows its mode whatever the flag says.
  const mode = usesIntegration ? executionMode(draft.config) : 'container';
  const hostMode = mode === 'host';
  const showModeChoice = usesIntegration && !editing && hostFlag;
  const showModeLocked = usesIntegration && editing && (hostFlag || hostMode);
  const hideField = (path: string) =>
    HOST_KEYS.has(path) || (hostMode && path.startsWith('container.') && path !== 'container.image_override');
  const integration = integrations.find((candidate) => candidate.id === draft.integrationId);
  const dirty = JSON.stringify(draft) !== JSON.stringify(draftFor(runner));
  const requestClose = useUnsavedChanges({ opened, dirty, saving: submitting, onClose });

  const update = (changes: Partial<Draft>) => setDraft((current) => ({ ...current, ...changes }));
  const step = steps[active];
  const fieldError = (key: string) => {
    const messages = errors.fields[key];
    return messages && messages.length > 0 ? messages.join(' ') : undefined;
  };

  const showErrors = (next: FormErrors) => {
    setErrors(next);
    const first = steps.findIndex((s) =>
      Object.keys(next.fields).some((field) => stepOfField(field) === s && next.fields[field].length > 0),
    );
    if (first !== -1) setActive(first);
  };

  const receiveServerErrors = (received: Record<string, unknown>) => {
    const next: FormErrors = { fields: {}, general: [] };
    const handled = new Set<string>(['config']);

    ATTRIBUTE_STEPS.forEach(({ attribute, camel, step: attributeStep }) => {
      handled.add(attribute).add(camel);
      const unique = [...new Set(errorMessages(received, ...new Set([attribute, camel])))];
      if (unique.length === 0) return;
      if (steps.includes(attributeStep)) next.fields[attribute] = unique;
      else next.general.push(...unique.map((message) => `${humanize(attribute)} ${message}`));
    });

    const placed = placeConfigErrors(errorMessages(received, 'config'), schema);
    Object.assign(next.fields, placed.byField);
    next.general.push(...placed.unplaced);

    Object.keys(received)
      .filter((key) => !handled.has(key))
      .forEach((key) => next.general.push(...errorMessages(received, key).map((m) => `${humanize(key)} ${m}`)));

    showErrors(next);
  };

  const localErrors = (): FormErrors => {
    const fields: Record<string, string[]> = {};
    if (schemaAt(schema, ACKNOWLEDGED_MOUNTS_PATH)) {
      const missing = writableHostMounts(draft.config).filter((m) => !acknowledgedMounts(draft.config).includes(m));
      if (missing.length > 0) {
        fields[pathKey(ACKNOWLEDGED_MOUNTS_PATH)] = [`Acknowledge every writable host mount: ${missing.join(', ')}`];
      }
    }
    if (!editing && usesIntegration && draft.integrationId === null)
      fields.integration = ['Choose a Coder integration'];
    if (draft.name.trim() === '') fields.name = ['Name is required'];
    if (draft.maxConcurrency === '') fields.max_concurrency = ['Max concurrency is required'];
    return { fields, general: [] };
  };

  const submit = () => {
    const local = localErrors();
    if (Object.keys(local.fields).length > 0) {
      showErrors(local);
      return;
    }

    const body: Record<string, FormDataConvertible> = {
      name: draft.name.trim(),
      max_concurrency: draft.maxConcurrency,
      max_environments: provisionable && draft.maxEnvironments !== '' ? draft.maxEnvironments : null,
      config: configForSubmit(draft.config, schema) as Record<string, FormDataConvertible>,
    };
    if (!editing) body.runner_type = draft.runnerType;
    if (!editing && usesIntegration) body.integration_id = draft.integrationId;
    if (draft.reusePolicy) body.reuse_policy = draft.reusePolicy;

    const options = {
      preserveScroll: true,
      // A refused create comes back to this page: keep the form open with what was entered.
      preserveState: true,
      onSuccess: () => onClose(),
      onError: (received: Record<string, unknown>) => receiveServerErrors(received),
      onFinish: () => setSubmitting(false),
    };

    setSubmitting(true);
    setErrors(NO_ERRORS);
    if (runner) router.patch(paths.runner(runner.id), { runner: body }, options);
    else router.post(paths.list, { runner: body }, options);
  };

  const reuseCopy = draft.runnerType ? REUSE_POLICY_COPY[draft.runnerType as Runner['runnerType']] : undefined;
  const reusePolicies = REUSE_POLICIES[draft.runnerType as Runner['runnerType']] ?? [];
  const defaultReuse = draft.runnerType ? DEFAULT_REUSE_POLICY[draft.runnerType as Runner['runnerType']] : undefined;
  const isLast = active === steps.length - 1;
  const canAdvance = step !== 'type' || !!option;

  return (
    <Modal
      opened={opened}
      onClose={requestClose}
      size="xl"
      title={<Text fw={600}>{runner ? `Edit ${runner.name}` : 'New runner'}</Text>}
    >
      <Stack gap="lg">
        <Stepper active={active} onStepClick={(index) => index < active && setActive(index)} size="xs">
          {steps.map((s) => (
            <Stepper.Step key={s} label={STEP_LABELS[s]} />
          ))}
        </Stepper>

        {errors.general.length > 0 && (
          <Alert color="red" variant="light" icon={<IconAlertCircle size={16} />} title="The runner was not saved">
            <Stack gap={2}>
              {errors.general.map((message) => (
                <Text key={message} fz="sm">
                  {message}
                </Text>
              ))}
            </Stack>
          </Alert>
        )}

        {step === 'type' && (
          <Radio.Group
            label="Runner type"
            value={draft.runnerType}
            error={fieldError('runner_type')}
            onChange={(value) =>
              update({
                runnerType: value,
                config: {},
                reusePolicy: null,
                // The only integration there is does not need choosing.
                integrationId: value === USES_INTEGRATION && integrations.length === 1 ? integrations[0].id : null,
              })
            }
          >
            <Stack gap="xs" mt="xs">
              {offeredTypes.map((type) => (
                <Radio.Card
                  key={type.runnerType}
                  value={type.runnerType}
                  radius="md"
                  p="md"
                  aria-label={runnerTypeTitle(type.runnerType)}
                >
                  <Group wrap="nowrap" align="flex-start" gap="sm">
                    <Radio.Indicator mt={2} />
                    <div>
                      <Text fw={600} fz="sm">
                        {runnerTypeTitle(type.runnerType)}
                      </Text>
                      {RUNNER_TYPE_COPY[type.runnerType] && (
                        <Text fz="sm" c="dimmed">
                          {RUNNER_TYPE_COPY[type.runnerType].description}
                        </Text>
                      )}
                    </div>
                  </Group>
                </Radio.Card>
              ))}
            </Stack>
            {integrationHidden && (
              <Text fz="sm" c="dimmed">
                Coder runners need an active Coder integration for this scope. Connect one on the project’s Integrations
                page first.
              </Text>
            )}
          </Radio.Group>
        )}

        {step === 'config' && option && (
          <Stack gap="lg">
            {usesIntegration && (
              <Stack gap="xs">
                {editing ? (
                  <TextInput
                    label={<FieldLabel hint={CODER_INTEGRATION_HINT}>Coder integration</FieldLabel>}
                    description="Chosen when the runner was created. To use another integration, create a new runner."
                    value={runner?.integration?.name ?? ''}
                    readOnly
                  />
                ) : (
                  <Select
                    label={<FieldLabel hint={CODER_INTEGRATION_HINT}>Coder integration</FieldLabel>}
                    description="It cannot be changed afterwards."
                    placeholder="Choose an integration"
                    required
                    data={integrations.map((candidate) => ({
                      value: String(candidate.id),
                      label: integrationLabel(candidate),
                    }))}
                    value={integration ? String(integration.id) : null}
                    error={fieldError('integration')}
                    onChange={(value) => update({ integrationId: value ? Number(value) : null })}
                  />
                )}
                <Text fz="xs" c="dimmed">
                  {CODER_COST_NOTE}
                </Text>
              </Stack>
            )}
            {showModeChoice && (
              <Radio.Group
                label={<FieldLabel hint={EXECUTION_MODE_COPY.host.description}>Execution mode</FieldLabel>}
                description="It cannot be changed afterwards."
                error={fieldError('execution_mode')}
                value={mode}
                onChange={(value) =>
                  update({
                    config: value === 'host' ? toHostConfig(draft.config, schema) : toContainerConfig(draft.config),
                  })
                }
              >
                <Stack gap="xs" mt="xs">
                  {(['container', 'host'] as const).map((value) => (
                    <Radio key={value} value={value} label={EXECUTION_MODE_COPY[value].label} />
                  ))}
                </Stack>
              </Radio.Group>
            )}
            {showModeLocked && (
              <TextInput
                label={<FieldLabel hint={EXECUTION_MODE_COPY[mode].description}>Execution mode</FieldLabel>}
                description={EXECUTION_MODE_LOCKED_NOTE}
                error={fieldError('execution_mode')}
                value={humanize(mode)}
                readOnly
              />
            )}
            {hostMode && (
              <Switch
                label={<FieldLabel hint={HOST_SUDO_COPY.description}>{HOST_SUDO_COPY.label}</FieldLabel>}
                checked={hostAgentSudo(draft.config)}
                error={fieldError('host.agent_sudo')}
                onChange={(event) =>
                  update({ config: setAt(draft.config, schema, AGENT_SUDO_PATH, event.currentTarget.checked) })
                }
              />
            )}
            <SchemaFields
              schema={schema}
              config={draft.config}
              onChange={(config) => update({ config })}
              errors={errors.fields}
              hidden={hideField}
              copy={hostMode ? HOST_CONTAINER_COPY : undefined}
            />
            <Radio.Group
              label={<FieldLabel hint={usesIntegration ? CODER_POLICY_HINT : undefined}>Reuse policy</FieldLabel>}
              value={draft.reusePolicy ?? defaultReuse ?? null}
              error={fieldError('reuse_policy')}
              onChange={(value) => update({ reusePolicy: value as Runner['reusePolicy'] })}
            >
              <Stack gap="xs" mt="xs">
                {reusePolicies.map((policy) => (
                  <Radio
                    key={policy}
                    value={policy}
                    label={
                      <FieldLabel hint={reuseCopy?.[policy]}>
                        {policy === defaultReuse ? `${humanize(policy)} (default)` : humanize(policy)}
                      </FieldLabel>
                    }
                  />
                ))}
              </Stack>
            </Radio.Group>
            {usesIntegration && (
              <Text fz="xs" c="dimmed">
                {CODER_POLICY_CHANGE_NOTE}
              </Text>
            )}
            {hostMode && (
              <Alert
                variant="light"
                color="orange"
                icon={<IconAlertCircle size={16} />}
                title="What host mode guarantees"
              >
                <Stack gap={4}>
                  {HOST_GUARANTEE_NOTES.map((note) => (
                    <Text key={note} fz="sm">
                      {note}
                    </Text>
                  ))}
                </Stack>
              </Alert>
            )}
            {draft.runnerType === 'manual' && (
              <Alert variant="light" color="blue" title="What a scrub keeps">
                <Stack gap={4}>
                  {SCRUB_FORM_NOTES.map((note) => (
                    <Text key={note} fz="sm">
                      {note}
                    </Text>
                  ))}
                </Stack>
              </Alert>
            )}
          </Stack>
        )}

        {step === 'limits' && (
          <Stack gap="md">
            <TextInput
              label="Name"
              required
              value={draft.name}
              error={fieldError('name')}
              onChange={(event) => update({ name: event.currentTarget.value })}
            />
            <NumberInput
              label={<FieldLabel hint="How many sessions may run on this runner at once.">Max concurrency</FieldLabel>}
              required
              min={1}
              allowDecimal={false}
              value={draft.maxConcurrency}
              error={fieldError('max_concurrency')}
              onChange={(value) => update({ maxConcurrency: typeof value === 'number' ? value : '' })}
            />
            {provisionable ? (
              <NumberInput
                label={
                  <FieldLabel hint="How many environments this runner may provision. Empty means the same as max concurrency.">
                    Max environments
                  </FieldLabel>
                }
                min={1}
                allowDecimal={false}
                value={draft.maxEnvironments}
                error={fieldError('max_environments')}
                onChange={(value) => update({ maxEnvironments: typeof value === 'number' ? value : '' })}
              />
            ) : (
              <Text fz="sm" c="dimmed">
                Max environments does not apply to a {runnerTypeTitle(draft.runnerType ?? '').toLowerCase()} runner:
                each machine you connect is one environment.
              </Text>
            )}
            {fieldError('max_environments') && !provisionable && (
              <Text fz="sm" c="red">
                {fieldError('max_environments')}
              </Text>
            )}
          </Stack>
        )}

        <Group justify="space-between">
          <Button variant="default" onClick={() => (active === 0 ? requestClose() : setActive(active - 1))}>
            {active === 0 ? 'Cancel' : 'Back'}
          </Button>
          {isLast ? (
            <Button onClick={submit} loading={submitting}>
              {runner ? 'Save runner' : 'Create runner'}
            </Button>
          ) : (
            <Button onClick={() => setActive(active + 1)} disabled={!canAdvance}>
              Next
            </Button>
          )}
        </Group>
      </Stack>
    </Modal>
  );
}

const LIMIT_FIELDS = new Set(['name', 'max_concurrency', 'max_environments']);

function stepOfField(field: string): Step {
  if (field === 'runner_type') return 'type';
  if (LIMIT_FIELDS.has(field)) return 'limits';
  return 'config';
}

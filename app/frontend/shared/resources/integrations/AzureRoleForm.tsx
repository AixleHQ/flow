import { Button, Group, NumberInput, Paper, Select, SimpleGrid, Stack, Switch, Text, TextInput } from '@mantine/core';
import { useState } from 'react';

import {
  AZURE_ROLE_KINDS,
  type AzureRole,
  type AzureRoleInput,
  type AzureRoleKind,
  saveAzureRole,
} from './azureActions';
import { HINT_BELOW } from './formHints';

// AzureRole::LIFETIMES
const MIN_LIFETIME = 900;
const MAX_LIFETIME = 3600;

type FieldErrors = Partial<Record<keyof AzureRoleInput | 'base', string>>;

const FIELDS: (keyof AzureRoleInput)[] = [
  'name',
  'kind',
  'tenantId',
  'clientId',
  'subscriptionId',
  'tokenLifetimeSeconds',
  'allowDrafts',
];

// Inertia hands back the model's errors with camelized keys; anything not about a field is shown under the form.
const fieldErrors = (errors: Record<string, string>): FieldErrors =>
  Object.entries(errors).reduce<FieldErrors>((acc, [key, message]) => {
    const field = FIELDS.find((f) => f === key) ?? 'base';
    acc[field] = acc[field] ? `${acc[field]} ${message}` : message;
    return acc;
  }, {});

interface Props {
  projectId: number;
  /** The role being edited; null adds one. */
  role: AzureRole | null;
  onDone: () => void;
}

export function AzureRoleForm({ projectId, role, onDone }: Props) {
  const [name, setName] = useState(role?.name ?? '');
  const [kind, setKind] = useState<AzureRoleKind>(role?.kind ?? 'app_registration');
  const [tenantId, setTenantId] = useState(role?.tenantId ?? '');
  const [clientId, setClientId] = useState(role?.clientId ?? '');
  const [subscriptionId, setSubscriptionId] = useState(role?.subscriptionId ?? '');
  const [lifetime, setLifetime] = useState<number | string>(role?.tokenLifetimeSeconds ?? MAX_LIFETIME);
  const [allowDrafts, setAllowDrafts] = useState(role?.allowDrafts ?? false);
  const [errors, setErrors] = useState<FieldErrors>({});
  const [saving, setSaving] = useState(false);

  const submit = () => {
    setErrors({});
    setSaving(true);
    saveAzureRole(
      projectId,
      role?.id ?? null,
      { name, kind, tenantId, clientId, subscriptionId, tokenLifetimeSeconds: Number(lifetime), allowDrafts },
      {
        onSuccess: onDone,
        onError: (errs) => setErrors(fieldErrors(errs)),
        onFinish: () => setSaving(false),
      },
    );
  };

  const incomplete = !name.trim() || !tenantId.trim() || !clientId.trim() || lifetime === '';

  return (
    <Paper withBorder p="md" radius="md">
      <Stack gap="sm">
        <Text size="sm" fw={600}>
          {role ? `Edit ${role.name}` : 'Add role'}
        </Text>
        <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="sm">
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Name"
            description="What a step passes to aixle-azure-token --role. Lowercase letters, digits and dashes."
            placeholder="ops"
            value={name}
            onChange={(e) => setName(e.currentTarget.value)}
            error={errors.name}
            autoFocus
          />
          <Select
            inputWrapperOrder={HINT_BELOW}
            label="Identity"
            description="An app registration, or a user-assigned managed identity."
            data={AZURE_ROLE_KINDS}
            value={kind}
            onChange={(value) => value && setKind(value as AzureRoleKind)}
            allowDeselect={false}
            error={errors.kind}
          />
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Tenant ID"
            description="The directory (tenant) ID, a GUID."
            placeholder="00000000-0000-0000-0000-000000000000"
            value={tenantId}
            onChange={(e) => setTenantId(e.currentTarget.value)}
            error={errors.tenantId}
          />
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Client ID"
            description="The application (client) ID of the app registration or the managed identity."
            placeholder="00000000-0000-0000-0000-000000000000"
            value={clientId}
            onChange={(e) => setClientId(e.currentTarget.value)}
            error={errors.clientId}
          />
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Subscription ID"
            description="Optional. The default subscription for the SDKs, Terraform and az."
            placeholder="00000000-0000-0000-0000-000000000000"
            value={subscriptionId}
            onChange={(e) => setSubscriptionId(e.currentTarget.value)}
            error={errors.subscriptionId}
          />
          <NumberInput
            inputWrapperOrder={HINT_BELOW}
            label="Token lifetime (seconds)"
            description={`From ${MIN_LIFETIME} to ${MAX_LIFETIME}. How long the --env assertion lasts.`}
            min={MIN_LIFETIME}
            max={MAX_LIFETIME}
            step={300}
            allowDecimal={false}
            value={lifetime}
            onChange={setLifetime}
            error={errors.tokenLifetimeSeconds}
          />
        </SimpleGrid>
        <Switch
          label="Allow draft test runs"
          description="A draft's test run of a workflow may use this role too. Off, only saved workflows may."
          checked={allowDrafts}
          onChange={(e) => setAllowDrafts(e.currentTarget.checked)}
          error={errors.allowDrafts}
        />
        {errors.base && (
          <Text size="sm" c="var(--app-danger-fg)">
            {errors.base}
          </Text>
        )}
        <Group justify="flex-end">
          <Button variant="default" onClick={onDone} disabled={saving}>
            Cancel
          </Button>
          <Button onClick={submit} loading={saving} disabled={incomplete}>
            {role ? 'Save role' : 'Add role'}
          </Button>
        </Group>
      </Stack>
    </Paper>
  );
}

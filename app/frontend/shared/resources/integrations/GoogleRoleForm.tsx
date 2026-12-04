import { Badge, Button, Chip, Group, NumberInput, Paper, SimpleGrid, Stack, Text, TextInput } from '@mantine/core';
import { useState } from 'react';

import { type GoogleRole, type GoogleRoleInput, saveGoogleRole, shortScope } from './googleActions';

// GoogleRole::LIFETIMES
const MIN_LIFETIME = 900;
const MAX_LIFETIME = 3600;

const SCOPE_PRESETS: { value: string; label: string }[] = [
  { value: 'spreadsheets', label: 'Sheets' },
  { value: 'drive', label: 'Drive' },
  { value: 'drive.readonly', label: 'Drive read-only' },
  { value: 'documents', label: 'Docs' },
  { value: 'calendar', label: 'Calendar' },
  { value: 'cloud-platform', label: 'Cloud Platform' },
  { value: 'bigquery', label: 'BigQuery' },
];

const PRESET_VALUES = new Set(SCOPE_PRESETS.map((p) => p.value));

type FieldErrors = Partial<Record<keyof GoogleRoleInput | 'base', string>>;

const FIELDS: (keyof GoogleRoleInput)[] = [
  'name',
  'workloadIdentityProvider',
  'serviceAccountEmail',
  'scopes',
  'tokenLifetimeSeconds',
];

// Hints of different lengths above the inputs push the two columns' inputs out of line.
const HINT_BELOW: ('label' | 'input' | 'description' | 'error')[] = ['label', 'input', 'description', 'error'];

// Inertia hands back the model's errors with camelized keys; anything not about a field is shown under the form.
const fieldErrors = (errors: Record<string, string>): FieldErrors =>
  Object.entries(errors).reduce<FieldErrors>((acc, [key, message]) => {
    const field = FIELDS.find((f) => f === key) ?? 'base';
    acc[field] = acc[field] ? `${acc[field]} ${message}` : message;
    return acc;
  }, {});

const splitScopes = (text: string) => text.split(/[\s,]+/).filter(Boolean);

export function RoleKindLines() {
  return (
    <Stack gap={4}>
      <Text size="xs">
        <b>Service account</b>: no key stored; reaches what you grant it in Google Cloud and share with it.
      </Text>
      <Group gap={6}>
        <Text size="xs" c="dimmed">
          <b>Bot user</b>: for mail, invitations and people&apos;s calendars; Flow stores its sign-in.
        </Text>
        <Badge size="xs" variant="light" color="gray">
          Coming next
        </Badge>
      </Group>
    </Stack>
  );
}

interface Props {
  projectId: number;
  /** The role being edited; null adds one. */
  role: GoogleRole | null;
  onDone: () => void;
}

export function GoogleRoleForm({ projectId, role, onDone }: Props) {
  const initialScopes = (role?.scopes ?? []).map(shortScope);
  const [name, setName] = useState(role?.name ?? '');
  const [serviceAccountEmail, setServiceAccountEmail] = useState(role?.serviceAccountEmail ?? '');
  const [provider, setProvider] = useState(role?.workloadIdentityProvider ?? '');
  const [presets, setPresets] = useState<string[]>(initialScopes.filter((s) => PRESET_VALUES.has(s)));
  const [otherScopes, setOtherScopes] = useState(initialScopes.filter((s) => !PRESET_VALUES.has(s)).join(' '));
  const [lifetime, setLifetime] = useState<number | string>(role?.tokenLifetimeSeconds ?? MAX_LIFETIME);
  const [errors, setErrors] = useState<FieldErrors>({});
  const [saving, setSaving] = useState(false);

  const scopes = [...new Set([...presets, ...splitScopes(otherScopes)])];

  const submit = () => {
    setErrors({});
    setSaving(true);
    saveGoogleRole(
      projectId,
      role?.id ?? null,
      {
        name,
        workloadIdentityProvider: provider,
        serviceAccountEmail,
        scopes,
        tokenLifetimeSeconds: Number(lifetime),
      },
      {
        onSuccess: onDone,
        onError: (errs) => setErrors(fieldErrors(errs)),
        onFinish: () => setSaving(false),
      },
    );
  };

  const incomplete =
    !name.trim() || !serviceAccountEmail.trim() || !provider.trim() || scopes.length === 0 || lifetime === '';

  return (
    <Paper withBorder p="md" radius="md">
      <Stack gap="sm">
        <Text size="sm" fw={600}>
          {role ? `Edit ${role.name}` : 'Add role'}
        </Text>
        <RoleKindLines />
        <SimpleGrid cols={{ base: 1, sm: 2 }} spacing="sm">
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Name"
            description="What a step passes to aixle-google-token --role. Lowercase letters, digits and dashes."
            placeholder="reports"
            value={name}
            onChange={(e) => setName(e.currentTarget.value)}
            error={errors.name}
            autoFocus
          />
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Service account"
            description="Its email. Share files, folders and calendars with this address."
            placeholder="reports-agent@acme.iam.gserviceaccount.com"
            value={serviceAccountEmail}
            onChange={(e) => setServiceAccountEmail(e.currentTarget.value)}
            error={errors.serviceAccountEmail}
          />
          <TextInput
            inputWrapperOrder={HINT_BELOW}
            label="Workload Identity provider"
            description="The provider's resource name, as gcloud or the console prints it."
            placeholder="projects/123456789/locations/global/workloadIdentityPools/flow-p7/providers/flow"
            value={provider}
            onChange={(e) => setProvider(e.currentTarget.value)}
            error={errors.workloadIdentityProvider}
          />
          <NumberInput
            inputWrapperOrder={HINT_BELOW}
            label="Token lifetime (seconds)"
            description={`From ${MIN_LIFETIME} to ${MAX_LIFETIME}.`}
            min={MIN_LIFETIME}
            max={MAX_LIFETIME}
            step={300}
            allowDecimal={false}
            value={lifetime}
            onChange={setLifetime}
            error={errors.tokenLifetimeSeconds}
          />
        </SimpleGrid>
        <Stack gap={6}>
          <Text size="sm" fw={500}>
            Scopes
          </Text>
          <Text size="xs" c="dimmed">
            What the token may be used for. The service account still reaches only what it was granted and shared.
          </Text>
          <Chip.Group multiple value={presets} onChange={setPresets}>
            <Group gap={6}>
              {SCOPE_PRESETS.map((preset) => (
                <Chip key={preset.value} value={preset.value} size="xs">
                  {preset.label}
                </Chip>
              ))}
            </Group>
          </Chip.Group>
          <TextInput
            label="Other scopes"
            description="Any other Google OAuth scopes, separated by spaces: devstorage.read_only, or the full URL."
            placeholder="admin.directory.user.readonly"
            value={otherScopes}
            onChange={(e) => setOtherScopes(e.currentTarget.value)}
            error={errors.scopes}
          />
        </Stack>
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

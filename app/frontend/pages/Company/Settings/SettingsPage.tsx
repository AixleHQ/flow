import type { FormDataConvertible } from '@inertiajs/core';
import { Head, router, usePage } from '@inertiajs/react';
import {
  Box,
  Button,
  Card,
  ColorInput,
  Divider,
  FileInput,
  Group,
  Image,
  NumberInput,
  Stack,
  Switch,
  Text,
  TextInput,
} from '@mantine/core';
import { useForm } from '@mantine/form';
import { modals } from '@mantine/modals';
import { notifications } from '@mantine/notifications';
import { IconAdjustments, IconLock, IconPalette, IconUpload, IconWorldWww } from '@tabler/icons-react';
import { zod4Resolver as zodResolver } from 'mantine-form-zod-resolver';
import { useEffect, useRef, useState } from 'react';
import { z } from 'zod';

import { AuthLayout } from 'layouts/AuthLayout';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import { companySettingsPath } from 'shared/routes';
import { ReservationsPausedAlert } from 'shared/ui';

import { SettingsTabs } from './SettingsTabs';

const brandingSchema = z.object({
  displayName: z.string().max(100).optional(),
  primaryColor: z.string().max(32).optional(),
  secondaryColor: z.string().max(32).optional(),
  logo: z.instanceof(File).nullable(),
  removeLogo: z.boolean(),
});

const workersSchema = z.object({
  // Empty means no limit at all, which is also unbilled. The arithmetic behind a
  // number is the server's to judge.
  capacity: z
    .string()
    .optional()
    .refine((v) => !v || /^[1-9]\d*$/.test(v), 'Must be a whole number greater than zero'),
});

interface CompanyProps {
  name: string;
  displayName: string | null;
  logoUrl: string | null;
  primaryColor: string;
  secondaryColor: string;
  interactivePagesEnabled?: boolean;
  pagesConfigured?: boolean;
}

interface CapacityAllocation {
  name: string;
  guaranteedSessions?: number | null;
  maxSessions: number | null;
}

interface Capacity {
  /** What the company may run at once, or null when it has no limit. */
  maxSessions: number | null;
  /** The fewest workers this installation allows a company. */
  minimum: number;
  /** What is left after its projects' reservations; null when there is no limit. */
  available: number | null;
  reserved: number;
  allocations: CapacityAllocation[];
  projectDefault: number;
  /** What the company runs on the free trial, where it has no number to choose; absent otherwise. */
  trialWorkers?: number | null;
  /** The projects reserve more than the company may run, so no reservation is kept. */
  reservationsPaused?: boolean;
  /** What the company may run right now: its limit under a trial or a spent allowance. */
  effectiveLimit?: number | null;
  /** A project's guarantee and its max are set apart (where we host). */
  split?: boolean;
  /** False in the hosted product: the number we invoice for is not self-serve. */
  canManage: boolean;
  /** This installation invoices for the number, so changing it asks first. */
  billed: boolean;
}

interface Props {
  company: CompanyProps;
  capacity: Capacity;
  canManage: boolean;
}

const SettingsPage = () => {
  const { company, capacity, canManage } = usePage<{ props: Props }>().props as unknown as Props;
  const pageErrors = (usePage().props as unknown as { errors?: Record<string, string> }).errors;
  const pageUrl = usePage().url;
  // The add-workers prompt links here with ?focus=workers.
  const workersInput = useRef<HTMLInputElement>(null);
  useEffect(() => {
    if (new URLSearchParams(pageUrl.split('?')[1] ?? '').get('focus') === 'workers') workersInput.current?.focus();
  }, [pageUrl]);

  const form = useForm({
    initialValues: {
      displayName: company.displayName || '',
      primaryColor: company.primaryColor,
      secondaryColor: company.secondaryColor,
      logo: null as File | null,
      removeLogo: false,
    },
    validate: zodResolver(brandingSchema),
  });

  const [isSubmitting, setIsSubmitting] = useState(false);

  const handleSubmit = (values: typeof form.values) =>
    new Promise<boolean>((resolve) => {
      setIsSubmitting(true);

      const callbacks = {
        preserveScroll: true,
        onSuccess: () => {
          setIsSubmitting(false);
          form.setFieldValue('logo', null);
          form.setFieldValue('removeLogo', false);
          form.resetDirty();
          notifications.show({ message: 'Company settings saved', color: 'green' });
          resolve(true);
        },
        onError: () => {
          setIsSubmitting(false);
          notifications.show({ message: 'Failed to save settings', color: 'red' });
        },
        onFinish: () => resolve(false),
      };

      // No `capacity` key: its absence is what tells the server the worker count
      // was not submitted, so saving branding never touches it.
      const companyValues: Record<string, FormDataConvertible> = {
        displayName: values.displayName.trim(),
        primaryColor: values.primaryColor,
        secondaryColor: values.secondaryColor,
        removeLogo: values.removeLogo,
      };

      // A File cannot travel as JSON, so a chosen logo turns the whole save into a
      // multipart POST that Rails reads as the PATCH it is.
      if (values.logo) {
        const fd = new FormData();
        fd.append('_method', 'PATCH');
        fd.append('company[logo]', values.logo);
        Object.entries(companyValues).forEach(([key, value]) => {
          fd.append(`company[${key}]`, String(value));
        });
        router.post(companySettingsPath(), fd, { ...callbacks, forceFormData: true });
        return;
      }

      router.patch(companySettingsPath(), { company: companyValues }, callbacks);
    });

  useUnsavedChanges({
    dirty: form.isDirty(),
    saving: isSubmitting,
    onSave: form.isValid() ? () => handleSubmit(form.getValues()) : undefined,
  });

  const workersForm = useForm({
    initialValues: { capacity: capacity.maxSessions != null ? String(capacity.maxSessions) : '' },
    validate: zodResolver(workersSchema),
  });

  const [isSavingWorkers, setIsSavingWorkers] = useState(false);

  const saveWorkers = (requested: string) => {
    setIsSavingWorkers(true);
    router.patch(
      companySettingsPath(),
      { capacity: requested },
      {
        preserveScroll: true,
        onSuccess: () => {
          setIsSavingWorkers(false);
          workersForm.resetDirty();
        },
        onError: () => {
          setIsSavingWorkers(false);
          notifications.show({ message: 'Failed to change workers', color: 'red' });
        },
      },
    );
  };

  const confirmWorkers = () => {
    if (workersForm.validate().hasErrors) return;

    const requested = workersForm.getValues().capacity.trim();
    if (!capacity.billed) {
      saveWorkers(requested);
      return;
    }

    modals.openConfirmModal({
      title: `Change workers from ${capacity.maxSessions ?? 'no limit'} to ${requested || 'no limit'}?`,
      children: <Text size="sm">The number of workers changes your bill.</Text>,
      labels: { confirm: 'Confirm change', cancel: 'Cancel' },
      cancelProps: { 'data-autofocus': true },
      onConfirm: () => saveWorkers(requested),
    });
  };

  // No onSave: leaving the page never changes what the company is billed for.
  useUnsavedChanges({ dirty: workersForm.isDirty(), saving: isSavingWorkers });

  return (
    <AuthLayout>
      <Head title={`Settings — ${company.name}`} />
      <SettingsTabs active="general" companyName={company.name}>
        <Stack gap="lg" maw={720}>
          <form onSubmit={form.onSubmit(handleSubmit)}>
            <Card withBorder padding="lg">
              <Group gap="xs" mb="md">
                <IconPalette size={18} />
                <Text fw={600}>Branding</Text>
              </Group>
              <Stack gap="md">
                <TextInput
                  label="Display name"
                  description={`Shown in place of “${company.name}” across the workspace. Leave empty to use the legal name.`}
                  placeholder={company.name}
                  disabled={!canManage}
                  {...form.getInputProps('displayName')}
                />
                <Group grow align="flex-start">
                  <ColorInput label="Primary color" disabled={!canManage} {...form.getInputProps('primaryColor')} />
                  <ColorInput label="Secondary color" disabled={!canManage} {...form.getInputProps('secondaryColor')} />
                </Group>
                <Box>
                  <Text fz="sm" fw={500} mb={6}>
                    Logo
                  </Text>
                  <Group align="center" gap="md">
                    {company.logoUrl && !form.values.removeLogo ? (
                      <Image src={company.logoUrl} alt={company.name} h={44} w="auto" fit="contain" />
                    ) : (
                      <Text fz="sm" c="dimmed">
                        None
                      </Text>
                    )}
                    {company.logoUrl && canManage && (
                      <Button
                        variant="subtle"
                        size="compact-sm"
                        color="red"
                        onClick={() => {
                          form.setFieldValue('removeLogo', !form.values.removeLogo);
                          form.setFieldValue('logo', null);
                        }}
                      >
                        {form.values.removeLogo ? 'Keep logo' : 'Remove logo'}
                      </Button>
                    )}
                  </Group>
                  <FileInput
                    mt="sm"
                    label="Replace logo"
                    description="PNG, JPEG, GIF, WebP or SVG, up to 5 MB."
                    placeholder="Choose a file"
                    accept="image/png,image/jpeg,image/gif,image/webp,image/svg+xml"
                    clearable
                    disabled={!canManage}
                    leftSection={<IconUpload size={16} />}
                    error={pageErrors?.logo}
                    value={form.values.logo}
                    onChange={(file) => {
                      form.setFieldValue('logo', file);
                      if (file) form.setFieldValue('removeLogo', false);
                    }}
                  />
                </Box>
                {canManage && (
                  <Group justify="flex-end">
                    <Button type="submit" loading={isSubmitting} disabled={!form.isDirty()}>
                      Save Changes
                    </Button>
                  </Group>
                )}
              </Stack>
            </Card>
          </form>

          <Card withBorder padding="lg">
            <Group gap="xs" mb="md">
              <IconAdjustments size={18} />
              <Text fw={600}>Workers</Text>
            </Group>
            <Stack gap="md">
              {capacity.canManage ? (
                <NumberInput
                  ref={workersInput}
                  label="Workers"
                  description={`How many sessions this company may run at once — each worker runs one. ${capacity.split ? 'Projects can be guaranteed workers out of it; the rest is shared by every project, each up to its own max.' : `Projects reserve workers out of it; those without a reservation share what is left, up to ${capacity.projectDefault} each.`} ${capacity.minimum > 1 ? `At least ${capacity.minimum} in this installation.` : 'Leave empty for no limit.'}`}
                  placeholder="No limit"
                  min={capacity.minimum}
                  allowDecimal={false}
                  allowNegative={false}
                  value={workersForm.values.capacity}
                  error={workersForm.errors.capacity || pageErrors?.capacity}
                  onChange={(v) => {
                    workersForm.setFieldValue('capacity', v === '' || v == null ? '' : String(v));
                  }}
                />
              ) : (
                <Box>
                  <Text fz="sm" fw={500}>
                    Workers
                  </Text>
                  <Group gap={6} mt={4}>
                    <Text fz="xl" fw={600}>
                      {capacity.trialWorkers ?? capacity.maxSessions ?? 'No limit'}
                    </Text>
                    <IconLock size={14} />
                    <Text fz="xs" c="dimmed">
                      {capacity.trialWorkers != null
                        ? 'one worker until a card is added — then choose how many'
                        : 'contact us to change this'}
                    </Text>
                  </Group>
                </Box>
              )}

              {capacity.reservationsPaused && capacity.effectiveLimit != null && (
                <ReservationsPausedAlert
                  reserved={capacity.reserved}
                  workers={capacity.effectiveLimit}
                  split={capacity.split}
                />
              )}

              {capacity.maxSessions != null && capacity.trialWorkers == null && (
                <Box>
                  <Divider mb="xs" />
                  {!capacity.reservationsPaused && (
                    <Text fz="xs" c="dimmed">
                      {capacity.split
                        ? `${capacity.reserved} of ${capacity.maxSessions} is guaranteed to projects, leaving ${capacity.available} shared by every project, each up to its own max.`
                        : `${capacity.reserved} of ${capacity.maxSessions} is reserved by projects, leaving ${capacity.available} shared by every project that has no reservation of its own.`}
                    </Text>
                  )}
                  {capacity.allocations.length > 0 && (
                    <Text fz="xs" c="dimmed" mt={4}>
                      {capacity.split ? 'Guaranteed' : 'Reserved'}:{' '}
                      {capacity.allocations.map((a) => `${a.name} ${a.guaranteedSessions ?? a.maxSessions}`).join(', ')}
                    </Text>
                  )}
                </Box>
              )}

              {capacity.canManage && (
                <Group justify="flex-end">
                  <Button onClick={confirmWorkers} loading={isSavingWorkers} disabled={!workersForm.isDirty()}>
                    Save workers
                  </Button>
                </Group>
              )}
            </Stack>
          </Card>

          <Card withBorder padding="lg">
            <Group gap="xs" mb="md">
              <IconWorldWww size={18} />
              <Text fw={600}>Interactive pages</Text>
            </Group>
            <Switch
              label="Allow interactive pages"
              description={
                company.pagesConfigured
                  ? 'Projects that turn them on can publish pages behind a password, with chat and reviews.'
                  : 'This installation has no pages domain, so pages stay off.'
              }
              checked={Boolean(company.interactivePagesEnabled)}
              disabled={!canManage}
              onChange={(event) =>
                router.patch(
                  companySettingsPath(),
                  { company: { interactive_pages_enabled: event.currentTarget.checked } },
                  { preserveScroll: true },
                )
              }
            />
          </Card>
        </Stack>
      </SettingsTabs>
    </AuthLayout>
  );
};

export default SettingsPage;

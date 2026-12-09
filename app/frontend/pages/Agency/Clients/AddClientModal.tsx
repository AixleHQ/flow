import { router } from '@inertiajs/react';
import { Alert, Button, Group, Modal, SegmentedControl, Stack, Text, TextInput } from '@mantine/core';
import { useForm } from '@mantine/form';
import { IconAlertCircle, IconSend } from '@tabler/icons-react';
import { zod4Resolver } from 'mantine-form-zod-resolver';
import { useState } from 'react';
import { z } from 'zod';

import { agencyClientRequestsPath } from 'shared/routes';

const schema = z
  .object({
    kind: z.enum(['proposal', 'request']),
    email: z.string().trim().email('Enter an email address'),
    workspaceName: z.string().trim().max(100, 'Keep the name under 100 characters'),
  })
  .superRefine((values, context) => {
    if (values.kind === 'proposal' && !values.workspaceName) {
      context.addIssue({ code: 'custom', path: ['workspaceName'], message: 'Name the workspace' });
    }
  });

type FormValues = z.infer<typeof schema>;

const INITIAL: FormValues = { kind: 'proposal', email: '', workspaceName: '' };

interface Props {
  agencySlug: string;
  opened: boolean;
  onClose: () => void;
}

/** Propose a new workspace to a client, or ask an existing one to accept the agency. */
export function AddClientModal({ agencySlug, opened, onClose }: Props) {
  const [sending, setSending] = useState(false);
  const [failure, setFailure] = useState<string | null>(null);
  const form = useForm<FormValues>({ initialValues: INITIAL, validate: zod4Resolver(schema) });
  const proposal = form.values.kind === 'proposal';

  const close = () => {
    form.reset();
    setFailure(null);
    onClose();
  };

  const submit = (values: FormValues) => {
    setFailure(null);
    setSending(true);
    router.post(
      agencyClientRequestsPath(agencySlug),
      {
        kind: values.kind,
        email: values.email.trim(),
        ...(values.kind === 'proposal' ? { workspaceName: values.workspaceName.trim() } : {}),
      },
      {
        preserveScroll: true,
        onSuccess: close,
        onError: (errors) => {
          const { email, workspaceName, ...rest } = errors;
          form.setErrors({ email, workspaceName });
          const other = Object.values(rest).filter(Boolean);
          if (other.length) setFailure(other.join(' '));
        },
        onFinish: () => setSending(false),
      },
    );
  };

  return (
    <Modal opened={opened} onClose={close} title="Add a client" size="md">
      <form onSubmit={form.onSubmit(submit)}>
        <Stack gap="md">
          <SegmentedControl
            fullWidth
            aria-label="Kind of client"
            data={[
              { value: 'proposal', label: 'New workspace' },
              { value: 'request', label: 'Existing workspace' },
            ]}
            {...form.getInputProps('kind')}
          />
          <Text size="sm" c="var(--app-text-secondary)">
            {proposal
              ? 'We email the client a link to create the workspace. They become its first admin, and it is your client from then on.'
              : "We ask the workspace's admins to accept you. If it already pays us, we confirm the partnership before it starts."}
          </Text>
          <TextInput
            label={proposal ? "Client's email" : 'Email of one of its admins'}
            placeholder="name@client.com"
            withAsterisk
            {...form.getInputProps('email')}
          />
          {proposal && (
            <TextInput
              label="Workspace name"
              placeholder="Acme"
              withAsterisk
              {...form.getInputProps('workspaceName')}
            />
          )}
          {failure && (
            <Alert color="red" icon={<IconAlertCircle size={16} />}>
              {failure}
            </Alert>
          )}
          <Group justify="flex-end">
            <Button variant="default" onClick={close} disabled={sending}>
              Cancel
            </Button>
            <Button type="submit" leftSection={<IconSend size={16} />} loading={sending}>
              {proposal ? 'Send proposal' : 'Send request'}
            </Button>
          </Group>
        </Stack>
      </form>
    </Modal>
  );
}

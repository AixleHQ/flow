import { Link, usePage } from '@inertiajs/react';
import { Alert, Button, Text } from '@mantine/core';
import { IconUsersPlus } from '@tabler/icons-react';

import { useLocalStorage } from 'shared/lib/hooks/useLocalStorage';
import { companySettingsBillingPath, companySettingsPath } from 'shared/routes';

import type { SharedProps } from './types';

/**
 * Whether to suggest adding workers, and how (AddWorkersPrompt on the server):
 * absent unless sessions have waited a while because every worker of the
 * company is busy, where we host.
 */
export interface AddWorkers {
  kind: 'card' | 'trial' | 'aws_marketplace' | 'ask_admin';
  listingUrl?: string | null;
}

const HIDDEN_FOR_MS = 7 * 24 * 60 * 60 * 1000;

const TEXT: Record<AddWorkers['kind'], string> = {
  card: 'Need more hands? Add a worker and the next session starts now.',
  trial: 'The trial runs one worker. Add a card to run more at once.',
  aws_marketplace: 'Add workers in your AWS Marketplace subscription.',
  ask_admin: 'Ask an admin to add workers.',
};

function Action({ prompt }: { prompt: AddWorkers }) {
  switch (prompt.kind) {
    case 'card':
      return (
        <Button size="xs" mt="xs" component={Link} href={companySettingsPath({ focus: 'workers' })}>
          Add workers
        </Button>
      );
    case 'trial':
      return (
        <Button size="xs" mt="xs" component={Link} href={companySettingsBillingPath()}>
          Add a card
        </Button>
      );
    case 'aws_marketplace':
      return prompt.listingUrl ? (
        <Button size="xs" mt="xs" component="a" href={prompt.listingUrl} target="_blank" rel="noreferrer">
          Open AWS Marketplace
        </Button>
      ) : null;
    default:
      return null;
  }
}

/** Inline, never a modal. Dismissed, it stays hidden from this person in this company for 7 days. */
export function AddWorkersPrompt({ prompt }: { prompt: AddWorkers | null | undefined }) {
  const user = usePage<SharedProps>().props.currentUser;
  const companyId = user?.currentCompany?.id;
  const key = user && companyId != null ? `flow:add-workers-dismissed:${user.id}:${companyId}` : null;
  const [dismissedAt, setDismissedAt] = useLocalStorage<number | null>(key, null);

  if (!prompt) return null;
  if (dismissedAt != null && Date.now() - dismissedAt < HIDDEN_FOR_MS) return null;

  return (
    <Alert
      color="orange"
      variant="light"
      icon={<IconUsersPlus size={16} />}
      withCloseButton
      closeButtonLabel="Dismiss"
      onClose={() => setDismissedAt(Date.now())}
    >
      <Text size="sm">{TEXT[prompt.kind]}</Text>
      <Action prompt={prompt} />
    </Alert>
  );
}

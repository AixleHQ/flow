import { Link, usePage } from '@inertiajs/react';
import { ActionIcon, Box, Button, Text } from '@mantine/core';
import { IconX } from '@tabler/icons-react';
import type { ReactNode } from 'react';

import { useLocalStorage } from 'shared/lib/hooks/useLocalStorage';
import { companySettingsBillingPath, companySettingsPath } from 'shared/routes';

import classes from './AddWorkersPrompt.module.css';
import type { SharedProps } from './types';

/**
 * Whether to suggest adding workers, and how (AddWorkersPrompt on the server):
 * absent unless sessions have waited a while because every worker of the
 * company is busy, where we host.
 */
export interface AddWorkers {
  kind: 'card' | 'trial' | 'aws_marketplace' | 'ask_owner';
  listingUrl?: string | null;
}

const HIDDEN_FOR_MS = 7 * 24 * 60 * 60 * 1000;

const TEXT: Record<AddWorkers['kind'], string> = {
  card: 'Need more hands? Add a worker and the next session starts now.',
  trial: 'The trial runs one worker. Add a card to run more at once.',
  aws_marketplace: 'Add workers in your AWS Marketplace subscription.',
  ask_owner: 'Ask an owner to add workers.',
};

// For a look back, where the next session may well start at once anyway.
const TEXT_LOOKING_BACK: typeof TEXT = { ...TEXT, card: 'Need more hands? With more workers, fewer sessions wait.' };

function Action({ prompt }: { prompt: AddWorkers }) {
  switch (prompt.kind) {
    case 'card':
      return (
        <Button size="xs" component={Link} href={companySettingsPath({ focus: 'workers' })}>
          Add a worker
        </Button>
      );
    case 'trial':
      return (
        <Button size="xs" component={Link} href={companySettingsBillingPath()}>
          Add a card
        </Button>
      );
    case 'aws_marketplace':
      return prompt.listingUrl ? (
        <Button size="xs" component="a" href={prompt.listingUrl} target="_blank" rel="noreferrer">
          Open AWS Marketplace
        </Button>
      ) : null;
    default:
      return null;
  }
}

interface Props {
  prompt: AddWorkers | null | undefined;
  /** A second line under the suggestion, such as what waits and for how long. */
  detail?: ReactNode;
  /** The waits are in the past: a period's report, not the queue right now. */
  lookingBack?: boolean;
}

/** Inline, never a modal. Hidden, it stays hidden from this person in this company for 7 days. */
export function AddWorkersPrompt({ prompt, detail, lookingBack = false }: Props) {
  const user = usePage<SharedProps>().props.currentUser;
  const companyId = user?.currentCompany?.id;
  const key = user && companyId != null ? `flow:add-workers-dismissed:${user.id}:${companyId}` : null;
  const [dismissedAt, setDismissedAt] = useLocalStorage<number | null>(key, null);

  if (!prompt) return null;
  if (dismissedAt != null && Date.now() - dismissedAt < HIDDEN_FOR_MS) return null;

  return (
    <Box component="section" aria-label="Add workers" className={classes.root}>
      <div className={classes.text}>
        <Text size="sm" fw={600} lh={1.4}>
          {(lookingBack ? TEXT_LOOKING_BACK : TEXT)[prompt.kind]}
        </Text>
        {detail && (
          <Text size="xs" c="var(--app-text-secondary)" mt={3}>
            {detail}
          </Text>
        )}
      </div>
      <Action prompt={prompt} />
      <ActionIcon variant="default" size="md" aria-label="Hide for 7 days" onClick={() => setDismissedAt(Date.now())}>
        <IconX size={14} />
      </ActionIcon>
    </Box>
  );
}

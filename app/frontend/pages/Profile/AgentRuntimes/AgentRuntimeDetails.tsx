import { Button } from '@mantine/core';
import { IconLogin } from '@tabler/icons-react';

import type { AgentCredential } from '@/types/generated';

import { formatUiDateTime } from 'shared/lib/formatDate';

import classes from './AgentRuntimes.module.css';
import { isRunnable, skipReason, type RuntimeStatus } from './runtimeStatus';
import type { RuntimeAgent } from './types';

interface AgentRuntimeDetailsProps {
  agent: RuntimeAgent;
  credential: AgentCredential;
  status: RuntimeStatus;
  position: number;
  total: number;
  isFirst: boolean;
  onSignIn: () => void;
}

export function AgentRuntimeDetails({
  agent,
  credential,
  status,
  position,
  total,
  isFirst,
  onSignIn,
}: AgentRuntimeDetailsProps) {
  const runnable = isRunnable(status);
  const skipped = status === 'signin' || status === 'limit';

  return (
    <div className={classes.details}>
      <div className={classes.detailsText}>{agent.description}</div>
      {status === 'signin' && <div className={classes.detailsError}>{skipReason(credential)}</div>}

      <dl className={classes.facts}>
        <dt>Run order</dt>
        <dd>
          {position} of {total}
          {skipped ? ' · skipped' : isFirst && total > 1 ? ' · runs first' : ''}
        </dd>
        <dt>{credential.signedInAt ? 'Signed in' : 'Configured'}</dt>
        <dd>{formatUiDateTime(credential.signedInAt ?? credential.createdAt)}</dd>
        <dt>Last used</dt>
        <dd>{formatUiDateTime(credential.lastUsedAt)}</dd>
        {runnable && credential.loginExpiresAt && (
          <>
            <dt>Expires</dt>
            <dd>{formatUiDateTime(credential.loginExpiresAt)}</dd>
          </>
        )}
      </dl>

      {credential.refreshError && (
        <>
          <div className={classes.techLabel}>Technical details</div>
          <pre className={classes.techError}>{credential.refreshError}</pre>
        </>
      )}

      {status !== 'signin' && (
        <div className={classes.detailsFooter}>
          <Button
            variant="default"
            size="xs"
            leftSection={<IconLogin size={13} aria-hidden />}
            onClick={onSignIn}
            fullWidth
          >
            Sign in again
          </Button>
        </div>
      )}
    </div>
  );
}

import { Button } from '@mantine/core';
import { IconCircleCheck, IconLogin, IconPalette } from '@tabler/icons-react';

import type { AgentCredential } from '@/types/generated';

import { formatUiDateTime } from 'shared/lib/formatDate';
import { StatusBadge } from 'shared/ui/StatusBadge';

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
  onConnectDesign: () => void;
}

// Design login layers a `designOauth` block onto an existing Claude login. It works on any base
// (claude.ai, the Claude Platform profile or the Console managed key), so it is offered once one exists.
const hasDesignBase = (credential: AgentCredential) =>
  credential.agentType === 'claude_code' &&
  ['claudeAiOauth', 'platformOauth', 'primaryApiKey'].some((key) => credential.configKeys.includes(key));

export function AgentRuntimeDetails({
  agent,
  credential,
  status,
  position,
  total,
  isFirst,
  onSignIn,
  onConnectDesign,
}: AgentRuntimeDetailsProps) {
  const runnable = isRunnable(status);
  const skipped = status === 'signin' || status === 'limit';
  const designConnected = credential.configKeys.includes('designOauth');

  const designButton = (
    <Button
      className={classes.addonAction}
      variant={designConnected ? 'subtle' : 'light'}
      size="compact-xs"
      onClick={onConnectDesign}
    >
      {designConnected ? 'Reconnect' : 'Connect'}
    </Button>
  );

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

      {hasDesignBase(credential) && (
        <>
          <div className={classes.techLabel}>Add-ons</div>
          <div className={classes.addon}>
            <div className={classes.addonHead}>
              <span className={classes.addonName}>
                <IconPalette size={14} aria-hidden />
                Claude Design
              </span>
              {designConnected ? (
                <StatusBadge tone="success" leftSection={<IconCircleCheck size={12} aria-hidden />}>
                  Connected
                </StatusBadge>
              ) : (
                designButton
              )}
            </div>
            {designConnected && designButton}
          </div>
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

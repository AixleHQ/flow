import { Link } from '@inertiajs/react';
import { Alert, Anchor, Button, CopyButton, Group, Loader, Text } from '@mantine/core';
import { modals } from '@mantine/modals';
import { notifications } from '@mantine/notifications';
import { IconArrowDownLeft, IconArrowUpRight, IconCheck, IconCopy } from '@tabler/icons-react';
import { type ReactNode, useEffect, useState } from 'react';

import { errorMessage } from 'shared/lib/apiError';
import { apiFetch } from 'shared/lib/apiFetch';
import { formatDateTimeShort } from 'shared/lib/formatDate';
import {
  companyProjectTaskPath,
  companyProjectWorkflowRunPath,
  emailsApiV1ProjectWorkflowTriggerPath,
  resumeEmailRepliesApiV1ProjectWorkflowTriggerPath,
  rotateEmailAddressApiV1ProjectWorkflowTriggerPath,
} from 'shared/routes';

import { AddressNameInput } from './AddressNameInput';
import { addressNameOf, emailOutcome, failedRecipients } from './emailTrigger';
import type { EmailInbox, TriggerEmail } from './types';

interface TriggerRef {
  projectId: number;
  workflowId: number;
  triggerId: number;
}

interface AddressProps extends TriggerRef {
  inbox: EmailInbox | null;
  onInboxChange: (inbox: EmailInbox) => void;
}

async function postForInbox(url: string, failure: string, body: object = {}): Promise<EmailInbox | null> {
  const res = await apiFetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok || !data.email_inbox) {
    notifications.show({ message: errorMessage(data) ?? failure, color: 'red' });
    return null;
  }
  return data.email_inbox as EmailInbox;
}

function ChangeAddressForm({ initialName, onChange }: { initialName: string; onChange: (name: string) => void }) {
  const [name, setName] = useState(initialName);

  return (
    <>
      <Text size="sm" mb="sm">
        The current address stops working immediately. Replies to earlier threads sent to it will be dropped.
      </Text>
      <AddressNameInput
        value={name}
        onChange={(next) => {
          setName(next);
          onChange(next);
        }}
      />
    </>
  );
}

export function EmailAddressField({ projectId, workflowId, triggerId, inbox, onInboxChange }: AddressProps) {
  const [resuming, setResuming] = useState(false);

  const changeAddress = () => {
    let name = inbox?.address_name ?? '';
    modals.openConfirmModal({
      title: 'Change address',
      children: (
        <ChangeAddressForm
          initialName={name}
          onChange={(next) => {
            name = next;
          }}
        />
      ),
      labels: { confirm: 'Change address', cancel: 'Cancel' },
      confirmProps: { color: 'red' },
      onConfirm: async () => {
        const changed = await postForInbox(
          rotateEmailAddressApiV1ProjectWorkflowTriggerPath(projectId, workflowId, triggerId),
          'Failed to change the address',
          { address_name: addressNameOf(name) },
        );
        if (changed) onInboxChange(changed);
      },
    });
  };

  const resumeReplies = async () => {
    setResuming(true);
    try {
      const resumed = await postForInbox(
        resumeEmailRepliesApiV1ProjectWorkflowTriggerPath(projectId, workflowId, triggerId),
        'Failed to resume replies',
      );
      if (resumed) onInboxChange(resumed);
    } finally {
      setResuming(false);
    }
  };

  return (
    <div style={{ marginBottom: 12 }}>
      <div style={{ fontSize: 13, fontWeight: 500, color: 'var(--app-text-primary)', marginBottom: 5 }}>Address</div>
      {inbox ? (
        <div>
          <div
            style={{
              fontSize: 13,
              fontFamily: 'var(--app-font-mono)',
              color: 'var(--app-text-primary)',
              overflowWrap: 'anywhere',
              marginBottom: 6,
            }}
          >
            {inbox.address}
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <CopyButton value={inbox.address}>
              {({ copied, copy }) => (
                <Button
                  size="compact-xs"
                  variant="light"
                  onClick={copy}
                  leftSection={copied ? <IconCheck size={12} /> : <IconCopy size={12} />}
                >
                  {copied ? 'Copied' : 'Copy'}
                </Button>
              )}
            </CopyButton>
            <Button size="compact-xs" variant="subtle" onClick={changeAddress}>
              Change address
            </Button>
          </div>
        </div>
      ) : (
        <div style={{ fontSize: 12, color: 'var(--app-text-tertiary)' }}>This trigger has no address.</div>
      )}
      {inbox?.replies_paused && (
        <Alert color="yellow" variant="light" mt={8} p="xs">
          <Text fz={12}>Replies from this address are paused: too many of them bounced or were reported as spam.</Text>
          <Button size="compact-xs" variant="light" mt={6} loading={resuming} onClick={resumeReplies}>
            Resume replies
          </Button>
        </Alert>
      )}
    </div>
  );
}

function EmailRow({ email, projectId }: { email: TriggerEmail; projectId: number }) {
  const inbound = email.direction === 'in';
  const DirectionIcon = inbound ? IconArrowDownLeft : IconArrowUpRight;
  const outcome = emailOutcome(email);
  const failures = failedRecipients(email);

  return (
    <li
      style={{
        display: 'flex',
        flexDirection: 'column',
        gap: 2,
        padding: '8px 0',
        borderBottom: '1px solid var(--app-border-default)',
        fontSize: 12,
        minWidth: 0,
      }}
    >
      <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
        <span role="img" aria-label={inbound ? 'Received' : 'Sent'} style={{ display: 'inline-flex' }}>
          <DirectionIcon size={13} style={{ color: 'var(--app-text-tertiary)' }} />
        </span>
        <span style={{ color: 'var(--app-text-tertiary)' }}>{formatDateTimeShort(email.created_at)}</span>
        <span
          style={{
            marginLeft: 'auto',
            color: outcome.failed ? 'var(--app-danger-fg)' : 'var(--app-text-secondary)',
            flexShrink: 0,
          }}
        >
          {outcome.label}
        </span>
      </div>
      <div style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
        <span style={{ color: 'var(--app-text-secondary)' }}>
          {inbound ? email.from : [...email.to, ...email.cc].join(', ')}
        </span>
        <span style={{ color: 'var(--app-text-tertiary)' }}> → </span>
        <span style={{ color: 'var(--app-text-primary)' }}>{email.subject || '(no subject)'}</span>
      </div>
      {failures.map((recipient) => (
        <div key={recipient.address} style={{ overflowWrap: 'anywhere' }}>
          <span style={{ color: 'var(--app-danger-fg)' }}>{recipient.address}</span>
          <span style={{ color: 'var(--app-text-tertiary)' }}>
            : {recipient.detail ?? (recipient.status === 'complained' ? 'marked as spam' : 'not delivered')}
          </span>
        </div>
      ))}
      {(email.workflow_run_id != null || email.board_task_number != null) && (
        <Group gap={10}>
          {email.workflow_run_id != null && (
            <Anchor component={Link} href={companyProjectWorkflowRunPath(projectId, email.workflow_run_id)} fz={12}>
              Run
            </Anchor>
          )}
          {email.board_task_number != null && (
            <Anchor component={Link} href={companyProjectTaskPath(projectId, email.board_task_number)} fz={12}>
              Task #{email.board_task_number}
            </Anchor>
          )}
        </Group>
      )}
    </li>
  );
}

export function RecentEmails({ projectId, workflowId, triggerId }: TriggerRef) {
  const [emails, setEmails] = useState<TriggerEmail[] | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let current = true;
    (async () => {
      try {
        const res = await apiFetch(emailsApiV1ProjectWorkflowTriggerPath(projectId, workflowId, triggerId));
        if (!res.ok) throw new Error(res.statusText);
        const data = await res.json();
        if (current) setEmails(data.emails ?? []);
      } catch {
        if (current) setFailed(true);
      }
    })();
    return () => {
      current = false;
    };
  }, [projectId, workflowId, triggerId]);

  let body: ReactNode;
  if (failed) {
    body = <div style={{ color: 'var(--app-danger-fg)' }}>Recent emails could not be loaded.</div>;
  } else if (emails === null) {
    body = <Loader size="xs" aria-label="Loading recent emails" />;
  } else if (emails.length === 0) {
    body = <div style={{ color: 'var(--app-text-tertiary)' }}>No emails yet. Send one to the address above.</div>;
  } else {
    body = (
      <ul aria-label="Recent emails" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
        {emails.map((email) => (
          <EmailRow key={email.id} email={email} projectId={projectId} />
        ))}
      </ul>
    );
  }

  return (
    <div style={{ borderTop: '1px solid var(--app-border-default)', paddingTop: 12, marginTop: 12, fontSize: 12 }}>
      <div style={{ fontSize: 13, fontWeight: 500, color: 'var(--app-text-primary)', marginBottom: 6 }}>
        Recent emails
      </div>
      {body}
    </div>
  );
}

import { Link } from '@inertiajs/react';
import { Anchor, Loader } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import {
  IconBolt,
  IconClock,
  IconColumns,
  IconGitPullRequest,
  IconMail,
  IconMessage,
  IconTicket,
  IconWebhook,
} from '@tabler/icons-react';
import { useCallback, useEffect, useState } from 'react';

import { errorMessage } from 'shared/lib/apiError';
import { apiFetch } from 'shared/lib/apiFetch';
import type { TrackerOption } from 'shared/resources/triggers/trackerTrigger';
import { TriggerCards } from 'shared/resources/triggers/TriggerCards';
import { TriggerFormPanel } from 'shared/resources/triggers/TriggerFormPanel';
import { type TriggerKind, triggerKindOptions } from 'shared/resources/triggers/triggerKinds';
import type {
  ChatProviderOption,
  RunAsOptions,
  Trigger,
  TriggerColumnOption,
  TriggerRepository,
} from 'shared/resources/triggers/types';
import { apiV1ProjectWorkflowTriggerPath, apiV1ProjectWorkflowTriggersPath } from 'shared/routes';

export type { Trigger } from 'shared/resources/triggers/types';

const KIND_ICONS: Record<TriggerKind, typeof IconBolt> = {
  column: IconColumns,
  schedule: IconClock,
  chat: IconMessage,
  webhook: IconWebhook,
  email: IconMail,
  tracker: IconTicket,
  pull_request: IconGitPullRequest,
};

interface TriggersTabProps {
  projectId: number;
  workflowId: number;
  columns: TriggerColumnOption[];
  trackers?: TrackerOption[];
  repositories?: TriggerRepository[];
  chatProviders?: ChatProviderOption[];
  emailTriggersAvailable?: boolean;
  projectName?: string | null;
  readOnly: boolean;
}

export function TriggersTab({
  projectId,
  workflowId,
  columns,
  trackers = [],
  repositories = [],
  chatProviders = [],
  emailTriggersAvailable = false,
  projectName = null,
  readOnly,
}: TriggersTabProps) {
  const [triggers, setTriggers] = useState<Trigger[]>([]);
  const [runAs, setRunAs] = useState<RunAsOptions | null>(null);
  const [loading, setLoading] = useState(false);
  const [panelOpen, setPanelOpen] = useState(false);
  const [editingTrigger, setEditingTrigger] = useState<Trigger | null>(null);
  const [defaultKind, setDefaultKind] = useState<string>('column');

  const load = useCallback(async () => {
    setLoading(true);
    try {
      const res = await apiFetch(apiV1ProjectWorkflowTriggersPath(projectId, workflowId));
      if (res.ok) {
        const data = await res.json();
        setTriggers(data.triggers ?? []);
        setRunAs(data.run_as ?? null);
      }
    } finally {
      setLoading(false);
    }
  }, [projectId, workflowId]);

  useEffect(() => {
    load();
  }, [load]);

  const remove = useCallback(
    async (t: Trigger) => {
      try {
        const url = apiV1ProjectWorkflowTriggerPath(
          projectId,
          workflowId,
          t.id,
          t.kind === 'column' ? { kind: 'column' } : {},
        );
        const res = await apiFetch(url, { method: 'DELETE' });
        if (res.ok) {
          setTriggers((prev) => prev.filter((x) => x.id !== t.id || x.kind !== t.kind));
        } else {
          console.error('Failed to delete trigger:', res.statusText);
        }
      } catch (error) {
        console.error('Error deleting trigger:', error);
      }
    },
    [projectId, workflowId],
  );

  const toggleEnabled = useCallback(
    async (t: Trigger, enabled: boolean) => {
      try {
        const url = apiV1ProjectWorkflowTriggerPath(
          projectId,
          workflowId,
          t.id,
          t.kind === 'column' ? { kind: 'column' } : {},
        );
        const res = await apiFetch(url, {
          method: 'PATCH',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ trigger: { enabled } }),
        });
        if (!res.ok) {
          const data = await res.json().catch(() => ({}));
          notifications.show({ message: errorMessage(data) ?? 'Failed to update the trigger', color: 'red' });
          return;
        }
        setTriggers((prev) => prev.map((x) => (x.id === t.id && x.kind === t.kind ? { ...x, enabled } : x)));
      } catch (error) {
        console.error('Error toggling trigger:', error);
      }
    },
    [projectId, workflowId],
  );

  const openAdd = (kind?: string) => {
    setEditingTrigger(null);
    setDefaultKind(kind ?? 'column');
    setPanelOpen(true);
  };

  const openEdit = (t: Trigger) => {
    setEditingTrigger(t);
    setPanelOpen(true);
  };

  const closePanel = () => {
    setPanelOpen(false);
    setEditingTrigger(null);
  };

  const onSaved = () => {
    closePanel();
    load();
  };

  const isEmpty = !loading && triggers.length === 0;
  const kindOptions = triggerKindOptions(projectId, { trackers, repositories, chatProviders, emailTriggersAvailable });

  return (
    <div style={{ position: 'relative', display: 'flex', height: '100%' }}>
      {/* Main content */}
      <div style={{ flex: 1, overflow: 'auto', padding: '28px 32px' }}>
        {/* Heading */}
        <div
          style={{
            fontSize: 16,
            fontWeight: 700,
            color: 'var(--text-1)',
            letterSpacing: '-0.02em',
            marginBottom: 4,
          }}
        >
          Triggers <span style={{ color: 'var(--text-3)', fontWeight: 400 }}>— how this workflow launches</span>
        </div>
        <div style={{ fontSize: 13, color: 'var(--text-2)', marginBottom: 20 }}>
          Any enabled trigger can start a run. Off-board triggers (Slack, webhook, email, tracker, pull request) decide
          what task the run is about via <strong style={{ color: 'var(--text-2)' }}>subject</strong>.
        </div>

        {loading ? (
          <div style={{ display: 'flex', justifyContent: 'center', padding: '48px 0' }}>
            <Loader size="sm" />
          </div>
        ) : isEmpty ? (
          /* Empty state */
          <div style={{ maxWidth: 640, margin: '48px auto 0', textAlign: 'center' }}>
            <div
              style={{
                width: 40,
                height: 40,
                borderRadius: 8,
                background: 'var(--bg-card)',
                border: '1px solid var(--border)',
                color: 'var(--text-2)',
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'center',
                margin: '0 auto 16px',
              }}
            >
              <IconBolt size={18} />
            </div>
            <div style={{ fontSize: 16, fontWeight: 600, color: 'var(--text-1)', marginBottom: 6 }}>
              Add your first trigger
            </div>
            <div style={{ fontSize: 12, color: 'var(--text-2)', lineHeight: 1.6, marginBottom: 24 }}>
              Choose how this workflow should launch. You can add more than one — any enabled trigger starts a run.
            </div>
            {!readOnly && (
              <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10, textAlign: 'left' }}>
                {kindOptions.map((opt) => {
                  const Icon = KIND_ICONS[opt.kind];
                  const blocked = opt.blocker !== null;
                  return (
                    <div
                      key={opt.kind}
                      aria-disabled={blocked || undefined}
                      onClick={blocked ? undefined : () => openAdd(opt.kind)}
                      style={{
                        display: 'flex',
                        alignItems: blocked ? 'flex-start' : 'center',
                        gap: 12,
                        padding: '14px 16px',
                        background: 'var(--bg-card)',
                        border: blocked ? '1px dashed var(--border)' : '1px solid var(--border)',
                        borderRadius: 8,
                        cursor: blocked ? 'default' : 'pointer',
                        transition: 'all 0.12s',
                      }}
                      onMouseEnter={(e) => {
                        if (blocked) return;
                        (e.currentTarget as HTMLElement).style.borderColor = 'var(--accent-muted)';
                        (e.currentTarget as HTMLElement).style.background = 'var(--bg-hover)';
                      }}
                      onMouseLeave={(e) => {
                        if (blocked) return;
                        (e.currentTarget as HTMLElement).style.borderColor = 'var(--border)';
                        (e.currentTarget as HTMLElement).style.background = 'var(--bg-card)';
                      }}
                    >
                      <div
                        style={{
                          width: 32,
                          height: 32,
                          borderRadius: 8,
                          background: 'var(--bg-card)',
                          border: '1px solid var(--border)',
                          color: blocked ? 'var(--text-3)' : 'var(--text-2)',
                          display: 'flex',
                          alignItems: 'center',
                          justifyContent: 'center',
                          flexShrink: 0,
                        }}
                      >
                        <Icon size={16} />
                      </div>
                      <div>
                        <div
                          style={{ fontSize: 13, fontWeight: 600, color: blocked ? 'var(--text-3)' : 'var(--text-1)' }}
                        >
                          {opt.label}
                        </div>
                        <div style={{ fontSize: 12, color: blocked ? 'var(--text-3)' : 'var(--text-2)', marginTop: 2 }}>
                          {opt.description}
                        </div>
                        {opt.blocker && (
                          <div style={{ fontSize: 12, color: 'var(--text-2)', marginTop: 6, lineHeight: 1.5 }}>
                            {opt.blocker.page && opt.blocker.href ? (
                              <>
                                {opt.blocker.action} on the{' '}
                                <Anchor component={Link} href={opt.blocker.href} fz={12}>
                                  {opt.blocker.page}
                                </Anchor>{' '}
                                page.
                              </>
                            ) : (
                              opt.blocker.action
                            )}
                          </div>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        ) : (
          <TriggerCards
            triggers={triggers}
            trackers={trackers}
            repositories={repositories}
            readOnly={readOnly}
            onEdit={openEdit}
            onDelete={remove}
            onToggle={toggleEnabled}
            onAdd={() => openAdd()}
          />
        )}
      </div>

      {/* Right-side panel */}
      {panelOpen && !readOnly && (
        <TriggerFormPanel
          projectId={projectId}
          workflowId={workflowId}
          columns={columns}
          trackers={trackers}
          repositories={repositories}
          chatProviders={chatProviders}
          emailTriggersAvailable={emailTriggersAvailable}
          projectName={projectName}
          runAs={runAs}
          editing={editingTrigger}
          defaultKind={defaultKind}
          onClose={closePanel}
          onSaved={onSaved}
        />
      )}
    </div>
  );
}

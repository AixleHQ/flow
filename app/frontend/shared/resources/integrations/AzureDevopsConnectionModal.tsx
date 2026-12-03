import { router } from '@inertiajs/react';
import { Alert, Button, Group, Loader, Modal, PasswordInput, Stack, Text } from '@mantine/core';
import { IconAlertCircle } from '@tabler/icons-react';
import { useCallback, useEffect, useMemo, useState } from 'react';

import type { Integration } from '@/types/generated';

import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';

import type { AzureDevopsProps, AzureSignIn } from './AzureDevopsConnectModal';
import { AzureCapabilityChecklist, AzureProjectChecklist } from './azureDevopsFields';
import { AzureDevopsSetupScript } from './AzureDevopsSetupScript';
import {
  type AzureConnectionGrant,
  type AzureDevopsProject,
  azureGrantSummary,
  type Inspection,
  postJson,
} from './azureDevopsShared';
import { requestJson } from './requestJson';

interface Props {
  integration: Integration | null;
  onClose: () => void;
  basePath: string;
  azureDevops: AzureDevopsProps;
  /** A Microsoft sign-in held on the server, after approving more projects sent the browser there. */
  signIn?: AzureSignIn | null;
}

const sameSet = (a: string[], b: string[]) => a.length === b.length && a.every((id) => b.includes(id));

const serviceHookNote = (grant: AzureConnectionGrant | undefined, projectId: string) => {
  const hooks = grant?.serviceHooks.filter((hook) => hook.projectId === projectId) ?? [];
  if (hooks.length === 0) return 'No Service Hooks yet. Test connection creates them.';
  const failing = hooks.filter((hook) => hook.status !== 'active');
  if (failing.length === 0) return `Service Hooks in place (${hooks.length})`;
  return `Service Hooks not delivering: ${failing.map((hook) => `${hook.eventType} (${hook.errorCode ?? hook.status})`).join(', ')}`;
};

// Edits a connection in place: its Azure projects and what agents may do. A
// project the organization has not approved goes through the same approval as
// connecting before the connection is pointed at it: an administrator's proof for
// Aixle's app (azure_devops_connect), the setup script and the app's own token
// for the customer's app (azure_devops_federated_connect).
export const AzureDevopsConnectionModal = ({ integration, onClose, basePath, azureDevops, signIn }: Props) => {
  const opened = !!integration;
  const appMode = integration?.azureAuthMode !== 'pat';
  const organization = integration?.azureOrganization ?? '';
  const grant = integration ? azureDevops.connections?.[String(integration.id)] : undefined;
  const federated = appMode && grant?.credentialKind === 'federated';
  const clientId = grant?.clientId ?? '';

  const [available, setAvailable] = useState<AzureDevopsProject[] | null>(null);
  const [listError, setListError] = useState<string | null>(null);
  const [adminProjects, setAdminProjects] = useState<AzureDevopsProject[] | null>(null);
  const [approving, setApproving] = useState(false);
  const [adminPat, setAdminPat] = useState('');
  const [verifying, setVerifying] = useState(false);
  const [projectIds, setProjectIds] = useState<string[]>([]);
  const [capabilities, setCapabilities] = useState<string[]>([]);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!integration) return;
    setAvailable(null);
    setListError(null);
    setAdminProjects(null);
    setApproving(false);
    setAdminPat('');
    setProjectIds(integration.azureProjectIds);
    setCapabilities(integration.azureCapabilities);
    setError(null);
  }, [integration]);

  useEffect(() => {
    if (!integration) return;
    let cancelled = false;
    requestJson(`${basePath}/${integration.id}/azure_devops_projects`, { method: 'GET' }, 'Could not list the projects')
      .then((result) => !cancelled && setAvailable(result.projects as AzureDevopsProject[]))
      .catch((e) => !cancelled && setListError(e instanceof Error ? e.message : 'Could not list the projects'));
    return () => {
      cancelled = true;
    };
  }, [basePath, integration]);

  const connectedIds = useMemo(() => integration?.azureProjectIds ?? [], [integration]);

  // Everything an administrator can see, once one has proved it: the projects to approve come from here.
  const inspect = useCallback(async () => {
    setError(null);
    setVerifying(true);
    try {
      const result = (await (federated
        ? postJson(`${basePath}/azure_devops_federated_inspect`, { organization, client_id: clientId })
        : postJson(`${basePath}/azure_devops_inspect`, {
            organization,
            ...(signIn ? { sign_in: signIn.handle } : { personal_access_token: adminPat.trim() }),
          }))) as Inspection;
      setAdminProjects(result.projects);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not list the organization’s projects');
    } finally {
      setVerifying(false);
    }
  }, [adminPat, basePath, clientId, federated, organization, signIn]);

  useEffect(() => {
    if (opened && appMode && signIn && adminProjects === null && !verifying && !error) void inspect();
  }, [adminProjects, appMode, error, inspect, opened, signIn, verifying]);

  const projects = useMemo(() => {
    const byId = new Map<string, AzureDevopsProject>();
    connectedIds.forEach((id, index) => byId.set(id, { id, name: integration?.azureProjectDisplayNames[index] ?? id }));
    for (const project of [...(available ?? []), ...(adminProjects ?? [])]) byId.set(project.id, project);
    const others = [...byId.values()]
      .filter((project) => !connectedIds.includes(project.id))
      .sort((a, b) => a.name.localeCompare(b.name));
    return [...connectedIds.map((id) => byId.get(id) as AzureDevopsProject), ...others];
  }, [adminProjects, available, connectedIds, integration]);

  const needsApproval = useCallback(
    (id: string) => appMode && !connectedIds.includes(id) && !(available ?? []).some((p) => p.id === id),
    [appMode, available, connectedIds],
  );
  const unapproved = projectIds.filter(needsApproval);
  const listedNothingNew = adminProjects !== null && adminProjects.every((p) => connectedIds.includes(p.id));

  const marks = (project: AzureDevopsProject) => {
    if (needsApproval(project.id)) return { badge: 'Needs approval' };
    if (!connectedIds.includes(project.id)) return {};
    const reachable = available === null || [...available, ...(adminProjects ?? [])].some((p) => p.id === project.id);
    if (!reachable) return { badge: 'Not reachable', note: 'This connection cannot read it now. It can be removed.' };
    return { note: azureDevops.webhooksEnabled ? serviceHookNote(grant, project.id) : undefined };
  };

  const dirty =
    !!integration &&
    (!!signIn ||
      adminPat !== '' ||
      !sameSet(projectIds, connectedIds) ||
      !sameSet(capabilities, integration.azureCapabilities));
  const requestClose = useUnsavedChanges({ opened, dirty, saving, onClose });

  const save = useCallback(async () => {
    if (!integration || projectIds.length === 0) return;
    setError(null);
    setSaving(true);
    if (unapproved.length > 0) {
      try {
        await (federated
          ? postJson(`${basePath}/azure_devops_federated_connect`, {
              organization,
              client_id: clientId,
              project_ids: unapproved,
            })
          : postJson(`${basePath}/azure_devops_connect`, {
              organization,
              ...(signIn ? { sign_in: signIn.handle } : { personal_access_token: adminPat.trim() }),
              project_ids: unapproved,
            }));
        setAdminPat('');
      } catch (e) {
        setError(e instanceof Error ? e.message : 'Azure DevOps did not approve the projects');
        setSaving(false);
        return;
      }
    }
    router.patch(
      `${basePath}/${integration.id}`,
      { azureProjectIds: projectIds, enabledCapabilities: capabilities },
      {
        preserveScroll: true,
        onSuccess: () => onClose(),
        onError: (errors) => {
          const message = typeof errors === 'object' && errors ? Object.values(errors).join(' ') : '';
          setError(message || 'Failed to save the Azure DevOps connection');
        },
        onFinish: () => setSaving(false),
      },
    );
  }, [
    adminPat,
    basePath,
    capabilities,
    clientId,
    federated,
    integration,
    onClose,
    organization,
    projectIds,
    signIn,
    unapproved,
  ]);

  const proofMissing = unapproved.length > 0 && !federated && !signIn && !adminPat.trim();

  return (
    <Modal opened={opened} onClose={requestClose} title="Edit Azure DevOps connection" centered size="lg">
      {integration && (
        <Stack gap="md">
          <Stack gap={4}>
            <Text size="sm" fw={500}>
              Granted in Azure
            </Text>
            <Text size="sm" c="dimmed">
              {azureGrantSummary(integration, grant)}
            </Text>
            {!azureDevops.webhooksEnabled && (
              <Text size="sm" c="dimmed">
                Azure cannot reach this deployment, so it sends no Service Hooks: CI gates resolve on the recovery
                sweep.
              </Text>
            )}
          </Stack>

          {listError && (
            <Alert color="yellow" icon={<IconAlertCircle size={16} />}>
              {listError}
            </Alert>
          )}
          {available === null && !listError && <Loader size="sm" aria-label="Loading projects" />}

          <AzureProjectChecklist
            projects={projects}
            value={projectIds}
            onChange={setProjectIds}
            marks={marks}
            description={
              appMode
                ? 'The projects the company approved for this organization. A project you remove must no longer hold repositories or Boards triggers of this connection.'
                : 'The projects this personal access token can read. A project you remove must no longer hold repositories or Boards triggers of this connection.'
            }
          />

          {appMode && !signIn && !approving && (
            <Group justify="space-between" wrap="nowrap" gap="sm">
              <Text size="sm" c="dimmed">
                A project that is not listed has not been approved for {organization} yet.
              </Text>
              <Button variant="subtle" size="compact-sm" style={{ flexShrink: 0 }} onClick={() => setApproving(true)}>
                Approve more projects
              </Button>
            </Group>
          )}

          {federated && approving && (
            <Alert color="gray" variant="light" title="Approve more projects">
              <Stack gap="xs">
                <Text size="sm">
                  Your app reaches a project once your Azure DevOps administrator runs the setup script again, naming
                  the new projects. Then list the projects your app can see: the ones you tick are approved when you
                  save, after Flow checks the app&apos;s permissions in them.
                </Text>
                <AzureDevopsSetupScript
                  basePath={basePath}
                  organization={organization}
                  clientId={clientId}
                  disabled={!clientId}
                  onError={setError}
                />
                <Group justify="flex-end">
                  <Button variant="default" size="xs" onClick={inspect} loading={verifying} disabled={!clientId}>
                    List your app&apos;s projects
                  </Button>
                </Group>
              </Stack>
            </Alert>
          )}

          {appMode && listedNothingNew && (
            <Text size="sm" c="dimmed">
              {federated
                ? `Your app reaches no other project in ${organization} yet. Run the setup script for the new ones, then list again.`
                : `Every project in ${organization} is already in this connection.`}
            </Text>
          )}

          {appMode && !federated && !signIn && approving && (
            <Alert color="gray" variant="light" title="Approve more projects">
              <Stack gap="xs">
                <Text size="sm">
                  Approving a project needs an administrator of {organization}, the same proof as connecting. Every
                  project they can see is then listed here, and the ones you tick are approved when you save.
                </Text>
                <Group>
                  <Button
                    component="a"
                    size="xs"
                    href={`${basePath}/azure_devops_sign_in?organization=${encodeURIComponent(organization)}&integration_id=${integration.id}`}
                  >
                    Sign in with Microsoft
                  </Button>
                </Group>
                <PasswordInput
                  label="Or an administrator personal access token"
                  description="Used once and never stored. Needs Member Entitlement Management (read & write), Project and team (read), and Security (manage)."
                  value={adminPat}
                  onChange={(e) => setAdminPat(e.currentTarget.value)}
                />
                <Group justify="flex-end">
                  <Button variant="default" size="xs" onClick={inspect} loading={verifying} disabled={!adminPat.trim()}>
                    List the organization&apos;s projects
                  </Button>
                </Group>
              </Stack>
            </Alert>
          )}

          {appMode && signIn && (
            <Text size="sm" c="dimmed">
              {verifying
                ? 'Checking your Microsoft sign-in…'
                : 'Signed in with Microsoft: every project you can see is listed, and the ones you tick are approved when you save.'}
            </Text>
          )}

          <AzureCapabilityChecklist value={capabilities} onChange={setCapabilities} />

          {error && (
            <Alert color="red" icon={<IconAlertCircle size={16} />}>
              {error}
            </Alert>
          )}
          {proofMissing && (
            <Text size="sm" c="dimmed">
              {unapproved.length === 1 ? 'A project you ticked needs' : 'Projects you ticked need'} approval: sign in
              with Microsoft or give an administrator token above.
            </Text>
          )}

          <Group justify="flex-end" gap="sm">
            <Button variant="default" onClick={requestClose}>
              Cancel
            </Button>
            <Button onClick={save} loading={saving} disabled={projectIds.length === 0 || proofMissing}>
              Save
            </Button>
          </Group>
        </Stack>
      )}
    </Modal>
  );
};

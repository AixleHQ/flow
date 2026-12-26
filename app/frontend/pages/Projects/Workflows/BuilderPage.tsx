import { arrayMove } from '@dnd-kit/sortable';
import { Head, router, usePage } from '@inertiajs/react';
import { Alert, Badge, Button, Group, Modal, Text, TextInput, Tooltip } from '@mantine/core';
import { notifications } from '@mantine/notifications';
import { IconArrowLeft, IconDeviceFloppy, IconInfoCircle, IconPlayerPlay, IconSparkles } from '@tabler/icons-react';
import { useCallback, useMemo, useState } from 'react';

import type {
  AwsOidcRolePicker,
  AzureRolePicker,
  ConfigItemPicker,
  GoogleRolePicker,
  IntegrationPicker,
  MCPServerPicker,
  Picker,
  Project,
  RunnerSummary,
  SkillPicker,
  Step,
  ToolPicker,
  Workflow,
} from '@/types/generated';

import type { AssetPickerItem } from 'shared/components/AssetPicker';
import type { ReferenceItem } from 'shared/components/ReferenceEditor/ReferenceEditor';
import { RunWorkflowDrawer } from 'shared/components/RunWorkflowDrawer';
import { HistoryButton } from 'shared/components/versions/HistoryButton';
import { ApiError, apiRequest, notifyApiFailure } from 'shared/lib/apiFetch';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { renameOutputReferences } from 'shared/lib/references';
import type { ToolGroup } from 'shared/lib/toolPicker';
import { useUnsavedChanges } from 'shared/lib/unsaved-changes/useUnsavedChanges';
import type { TrackerOption } from 'shared/resources/triggers/trackerTrigger';
import type { ChatProviderOption, TriggerRepository } from 'shared/resources/triggers/types';
import { companyProjectsPath, companyProjectWorkflowsPath } from 'shared/routes';
import { UnsavedChangesNotice } from 'shared/ui/UnsavedChangesNotice';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { BaseResourcesTab } from './BaseResourcesTab';
import { aggregatePayload, draftStep, draftSubStep, remapSelection, snapshotOf, stepKey } from './builderDraft';
import classes from './BuilderPage.module.css';
import { downstreamIds, type IssueFix, isPlainSpecName, sessionLabel, type WorkflowIssue } from './dataFlow';
import { DraftActions } from './DraftActions';
import { EditInDraftButton, SaveToLiveModal } from './LiveDraftControls';
import { ModelSuggestionsModal } from './ModelSuggestionsModal';
import { availableInputs, buildReferenceCatalog } from './referenceCatalog';
import { RunsTab } from './RunsTab';
import { SessionEditorPanel } from './SessionEditorPanel';
import { SessionTreeNav } from './SessionTreeNav';
import type { Selection } from './SessionTreeNav';
import { StepEditorPanel } from './StepEditorPanel';
import { TriggersTab } from './TriggersTab';
import { dataFlowKey, useWorkflowIssues } from './useWorkflowIssues';
import { type DraftOf, type OpenDraft, useLeaveTo } from './workflowDraft';
import { DraftOfBanner, OpenDraftBanner } from './WorkflowDraftBanners';

type ProjectOrNull = Project | null;
type AssetSpec = Step['outputAssetSpecs'][number];
interface AgentModel {
  modelId: string;
  displayName: string;
  reasoningEffortLevels: string[];
}
interface AgentModelsEntry {
  agentType: string;
  models: AgentModel[];
  defaultModel?: string | null;
}

type Props = {
  project: ProjectOrNull;
  workflow: Workflow;
  steps: Step[];
  agents?: Picker[];
  tools?: ToolPicker[];
  toolGroups?: ToolGroup[];
  skills?: SkillPicker[];
  mcpServers?: MCPServerPicker[];
  assets?: AssetPickerItem[];
  repositories?: Picker[];
  configItems?: ConfigItemPicker[];
  /** AWS roles of the project's Cloud access integration; empty without one. */
  awsOidcRoles?: AwsOidcRolePicker[];
  /** Google Cloud roles of the project's Cloud access integration; empty without one. */
  googleRoles?: GoogleRolePicker[];
  /** Azure roles of the project's Cloud access integration; empty without one. */
  azureRoles?: AzureRolePicker[];
  /** Coder, Slack and Teams integrations a workflow or a step can attach. */
  integrations?: IntegrationPicker[];
  agentModels?: AgentModelsEntry[];
  runners?: RunnerSummary[];
  readOnly: boolean;
  configuredAgents: string[];
  defaultAgentRuntime?: string | null;
  boardColumns?: { id: number; name: string; boundWorkflowName?: string | null }[];
  trackers?: TrackerOption[];
  pages?: Picker[];
  pageChatEnableToolId?: number | null;
  externalTrigger?: boolean;
  // Not `repositories`: that deferred prop is the step pickers' list.
  triggerRepositories?: TriggerRepository[];
  chatProviders?: ChatProviderOption[];
  emailTriggersAvailable?: boolean;
  /** The deployment has a key for the classifier that rates steps for Suggest models. */
  modelSuggestionsAvailable?: boolean;
  /** Data-flow issues of the saved workflow; absent from a server that predates the check. */
  issues?: WorkflowIssue[];
  draft?: OpenDraft | null;
  draftOf?: DraftOf | null;
  /** Enabled triggers and bound board columns that start this workflow. */
  activeTriggerCount?: number;
  /** Signed stream that names the project's sessions and runs that changed. */
  runsCableStream?: string;
};

interface AggregateResponse {
  workflow: Workflow;
  steps: Step[];
  currentVersionNumber: number;
  versionCreated: boolean;
  // Optional for one release: a pod still on the previous version answers without it.
  issues?: WorkflowIssue[];
}

const TABS = [
  { value: 'sessions', label: 'Sessions' },
  { value: 'triggers', label: 'Triggers' },
  { value: 'base-resources', label: 'Base Resources' },
  { value: 'runs', label: 'Runs' },
] as const;

type Tab = (typeof TABS)[number]['value'];

const BuilderPage = () => {
  const {
    project,
    workflow: initialWorkflow,
    steps: initialSteps,
    agents: rawAgents,
    tools: rawTools,
    toolGroups: rawToolGroups,
    skills: rawSkills,
    mcpServers: rawMcpServers,
    assets: rawAssets,
    repositories: rawRepositories,
    configItems: rawConfigItems,
    awsOidcRoles: rawAwsOidcRoles,
    googleRoles: rawGoogleRoles,
    azureRoles: rawAzureRoles,
    integrations: rawIntegrations,
    agentModels: rawAgentModels,
    runners: rawRunners,
    readOnly,
    configuredAgents,
    defaultAgentRuntime,
    boardColumns,
    trackers,
    pages,
    pageChatEnableToolId = null,
    externalTrigger = false,
    triggerRepositories,
    chatProviders,
    emailTriggersAvailable,
    modelSuggestionsAvailable = false,
    issues: initialIssues,
    draft: openDraft = null,
    draftOf = null,
    activeTriggerCount = 0,
    runsCableStream,
  } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();

  const agents = rawAgents ?? [];
  const toolGroups = rawToolGroups ?? [];
  // Memoized: the reference catalog is rebuilt from these, and deferred props start out undefined.
  const tools = useMemo(() => rawTools ?? [], [rawTools]);
  const skills = useMemo(() => rawSkills ?? [], [rawSkills]);
  const mcpServers = useMemo(() => rawMcpServers ?? [], [rawMcpServers]);
  const assets = useMemo(() => rawAssets ?? [], [rawAssets]);
  const configItems = useMemo(() => rawConfigItems ?? [], [rawConfigItems]);
  const repositories = rawRepositories ?? [];
  const awsOidcRoles = rawAwsOidcRoles ?? [];
  const googleRoles = rawGoogleRoles ?? [];
  const azureRoles = rawAzureRoles ?? [];
  const integrations = rawIntegrations ?? [];
  const agentModels = rawAgentModels ?? [];
  const runners = rawRunners ?? [];
  const catalogLoading = [rawAssets, rawMcpServers, rawTools, rawSkills, rawConfigItems].some((p) => p === undefined);

  const projectId = project?.id ?? null;
  const archived = initialWorkflow.archivedAt != null;
  const backPath = projectId
    ? companyProjectWorkflowsPath(projectId, archived ? { view: 'archived' } : undefined)
    : companyProjectsPath();

  const [workflow, setWorkflow] = useState(initialWorkflow);
  const [steps, setSteps] = useState(initialSteps);
  // What the server holds: the editor is dirty while its state differs from this.
  const [savedSnapshot, setSavedSnapshot] = useState(() => snapshotOf(initialWorkflow, initialSteps));
  const [saving, setSaving] = useState(false);
  const tabs = TABS.filter((tab) => !(draftOf && tab.value === 'triggers'));
  const [activeTab, setActiveTab] = useState<Tab>(() => {
    const asked = new URLSearchParams(window.location.search).get('tab');
    return tabs.find((tab) => tab.value === asked)?.value ?? 'sessions';
  });
  // The address keeps the tab, so Back from a run returns to the list it was opened from.
  const openTab = (tab: Tab) => {
    setActiveTab(tab);
    const url = new URL(window.location.href);
    if (tab === 'sessions') url.searchParams.delete('tab');
    else url.searchParams.set('tab', tab);
    router.replace({ url: `${url.pathname}${url.search}`, preserveState: true, preserveScroll: true });
  };
  const [selection, setSelection] = useState<Selection | null>(() =>
    initialSteps.length > 0 ? { mode: 'session', sessionId: initialSteps[0].id } : null,
  );
  const [deleteStepConfirm, setDeleteStepConfirm] = useState<number | null>(null);
  const [runModalOpen, setRunModalOpen] = useState(false);
  const [savePromptOpen, setSavePromptOpen] = useState(false);
  const [suggestOpen, setSuggestOpen] = useState(false);
  const { leaving, leaveTo } = useLeaveTo();

  const sortedSteps = useMemo(() => [...steps].sort((a, b) => a.position - b.position), [steps]);
  const dirty = !readOnly && snapshotOf(workflow, steps) !== savedSnapshot;
  const { issues, replaceIssues } = useWorkflowIssues({ projectId, workflow, sortedSteps, initialIssues });

  // Run button guard (AC10)
  const canRun = useMemo(() => steps.some((s) => (s.instructions ?? '').trim().length > 0), [steps]);

  const updateWorkflowField = useCallback((field: string, value: unknown) => {
    setWorkflow((w) => ({ ...w, [field]: value }));
  }, []);

  // --- Session (Step) editing: local until Save ---
  const createSession = useCallback(
    (name: string) => {
      const step = draftStep(steps, name);
      setSteps([...steps, step]);
      setSelection({ mode: 'session', sessionId: step.id });
    },
    [steps],
  );

  const deleteSession = useCallback(
    (stepId: number) => {
      setSteps((prev) =>
        prev
          .filter((s) => s.id !== stepId)
          .map((s) => ({ ...s, dependsOnStepIds: s.dependsOnStepIds.filter((id) => id !== stepId) })),
      );
      if (selection?.sessionId === stepId) setSelection(null);
      setDeleteStepConfirm(null);
    },
    [selection],
  );

  const reorderSessions = useCallback(
    (oldIndex: number, newIndex: number) => {
      const reordered = arrayMove(sortedSteps, oldIndex, newIndex);
      setSteps(reordered.map((s, i) => ({ ...s, position: i + 1 })));
    },
    [sortedSteps],
  );

  const updateStepField = useCallback((stepId: number, field: string, value: unknown) => {
    setSteps((prev) => prev.map((s) => (s.id === stepId ? { ...s, [field]: value } : s)));
  }, []);

  const updateStepFields = useCallback((stepId: number, fields: Partial<Step>) => {
    setSteps((prev) => prev.map((s) => (s.id === stepId ? { ...s, ...fields } : s)));
  }, []);

  // --- Sub-step management ---
  const addSubStep = useCallback(
    (sessionId: number, stepName?: string) => {
      const step = steps.find((s) => s.id === sessionId);
      if (!step) return;
      const sub = draftSubStep(steps, step, stepName);
      setSteps(steps.map((s) => (s.id === sessionId ? { ...s, subSteps: [...s.subSteps, sub] } : s)));
      setSelection({ mode: 'step', sessionId, stepId: sub.id });
    },
    [steps],
  );

  const removeSubStep = useCallback(
    (sessionId: number, subStepId: number) => {
      setSteps((prev) =>
        prev.map((s) => (s.id === sessionId ? { ...s, subSteps: s.subSteps.filter((ss) => ss.id !== subStepId) } : s)),
      );
      if (selection?.mode === 'step' && selection.stepId === subStepId) {
        setSelection({ mode: 'session', sessionId });
      }
    },
    [selection],
  );

  const handleSubStepFieldChange = useCallback(
    (sessionId: number, subStepId: number, field: string, value: unknown) => {
      setSteps((prev) =>
        prev.map((s) =>
          s.id === sessionId
            ? { ...s, subSteps: s.subSteps.map((ss) => (ss.id === subStepId ? { ...ss, [field]: value } : ss)) }
            : s,
        ),
      );
    },
    [],
  );

  const reorderSubSteps = useCallback((sessionId: number, oldIndex: number, newIndex: number) => {
    setSteps((prev) =>
      prev.map((s) => {
        if (s.id !== sessionId) return s;
        const sorted = [...s.subSteps].sort((a, b) => a.position - b.position);
        return { ...s, subSteps: arrayMove(sorted, oldIndex, newIndex).map((ss, i) => ({ ...ss, position: i + 1 })) };
      }),
    );
  }, []);

  const handleAssetSpecsChange = useCallback(
    (stepId: number, field: 'inputAssetSpecs' | 'outputAssetSpecs', specs: AssetSpec[]) => {
      setSteps((prev) => prev.map((s) => (s.id === stepId ? { ...s, [field]: specs } : s)));
    },
    [],
  );

  // A renamed output keeps every `@` reference to it, in every session.
  const renameOutput = useCallback((stepId: number, before: string, after: string) => {
    if (!isPlainSpecName(before) || !isPlainSpecName(after)) return;
    setSteps((prev) =>
      prev.map((s) =>
        s.instructions
          ? { ...s, instructions: renameOutputReferences(s.instructions, stepKey(stepId), before, after) }
          : s,
      ),
    );
  }, []);

  const stepByKey = useCallback((key: string) => steps.find((s) => stepKey(s.id) === key) ?? null, [steps]);

  // What inserting a reference, or a fix offered by the check, changes so the reference works at run time.
  const applyFix = useCallback(
    (stepId: number, fix: IssueFix) => {
      const session = steps.find((s) => s.id === stepId);
      if (!session) return;
      if (fix.kind === 'attach_asset') {
        if (!session.assetIds.includes(fix.assetId))
          updateStepField(stepId, 'assetIds', [...session.assetIds, fix.assetId]);
      } else if (fix.kind === 'attach_mcp_server') {
        if (!session.mcpServerIds.includes(fix.mcpServerId))
          updateStepField(stepId, 'mcpServerIds', [...session.mcpServerIds, fix.mcpServerId]);
      } else if (fix.kind === 'attach_tool') {
        if (!session.toolIds.includes(fix.toolId)) updateStepField(stepId, 'toolIds', [...session.toolIds, fix.toolId]);
      } else if (fix.kind === 'attach_skill') {
        if (!session.skillIds.includes(fix.skillId))
          updateStepField(stepId, 'skillIds', [...session.skillIds, fix.skillId]);
      } else if (fix.kind === 'attach_config_item') {
        if (!session.configItemIds.includes(fix.configItemId))
          updateStepField(stepId, 'configItemIds', [...session.configItemIds, fix.configItemId]);
      } else {
        const dependency = stepByKey(fix.stepKey);
        if (!dependency || dependency.id === stepId || session.dependsOnStepIds.includes(dependency.id)) return;
        if (downstreamIds(steps, stepId).has(dependency.id)) return;
        updateStepField(stepId, 'dependsOnStepIds', [...session.dependsOnStepIds, dependency.id]);
        notifications.show({
          color: 'blue',
          message: `${sessionLabel(sortedSteps, stepId)} now runs after ${sessionLabel(sortedSteps, dependency.id)}`,
        });
      }
    },
    [steps, sortedSteps, stepByKey, updateStepField],
  );

  const fixLabel = useCallback(
    (fix: IssueFix): string | null => {
      if (fix.kind === 'attach_asset') {
        const asset = assets.find((a) => a.id === fix.assetId);
        return asset ? `Attach ${asset.name}` : null;
      }
      if (fix.kind === 'attach_mcp_server') {
        const server = mcpServers.find((m) => m.id === fix.mcpServerId);
        return server ? `Attach ${server.name}` : null;
      }
      if (fix.kind === 'attach_tool') {
        const tool = tools.find((t) => t.id === fix.toolId);
        return tool ? `Attach ${tool.name}` : null;
      }
      if (fix.kind === 'attach_skill') {
        const skill = skills.find((sk) => sk.id === fix.skillId);
        return skill ? `Attach ${skill.name}` : null;
      }
      if (fix.kind === 'attach_config_item') {
        const configItem = configItems.find((c) => c.id === fix.configItemId);
        return configItem ? `Attach ${configItem.name}` : null;
      }
      const dependency = stepByKey(fix.stepKey);
      return dependency ? `Run after ${sessionLabel(sortedSteps, dependency.id)}` : null;
    },
    [assets, mcpServers, tools, skills, configItems, sortedSteps, stepByKey],
  );

  const problemCounts = useMemo(() => {
    const counts: Record<number, number> = {};
    for (const issue of issues) {
      if (issue.severity !== 'error') continue;
      const step = stepByKey(issue.stepKey);
      if (step) counts[step.id] = (counts[step.id] ?? 0) + 1;
    }
    return counts;
  }, [issues, stepByKey]);

  // --- Save: the whole workflow, one request, one version ---
  const save = useCallback(async () => {
    if (projectId == null) return false;
    setSaving(true);
    try {
      const result = await apiRequest<AggregateResponse>(
        `/api/v1/projects/${projectId}/workflows/${workflow.id}/aggregate`,
        {
          method: 'PUT',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            baseVersion: workflow.currentVersionNumber,
            aggregate: aggregatePayload(workflow, sortedSteps),
          }),
        },
      );
      setSelection((current) => remapSelection(current, sortedSteps, result.steps));
      setWorkflow(result.workflow);
      setSteps(result.steps);
      setSavedSnapshot(snapshotOf(result.workflow, result.steps));
      // Browser Back mounts the builder again from the props kept in history. Left as they were,
      // they bring back the workflow from before this save, and the next save is refused as stale.
      // Awaited, since going back right after the save would cancel the replacement.
      await new Promise<void>((done) => {
        router.replace<Props>({
          // The page may have been left while the request ran: another page's props stay as they are.
          props: (props) =>
            props.workflow?.id === result.workflow.id
              ? { ...props, workflow: result.workflow, steps: result.steps, issues: result.issues ?? props.issues }
              : props,
          preserveState: true,
          preserveScroll: true,
          onFinish: () => done(),
        });
      });
      if (result.issues) {
        const savedSteps = [...result.steps].sort((a, b) => a.position - b.position);
        replaceIssues(result.issues, dataFlowKey(result.workflow, savedSteps));
      }
      notifications.show({
        color: 'green',
        message: result.versionCreated ? `Saved as version ${result.currentVersionNumber}` : 'Nothing to save',
      });
      return true;
    } catch (error) {
      if (error instanceof ApiError && error.status === 409) {
        notifications.show({
          color: 'red',
          autoClose: false,
          message: `${error.message} Your edits are still here — copy what you need, then reload.`,
        });
      } else {
        notifyApiFailure(error, 'The workflow was not saved');
      }
      return false;
    } finally {
      setSaving(false);
    }
  }, [projectId, workflow, sortedSteps, replaceIssues]);
  useUnsavedChanges({ dirty, saving: saving || leaving, onSave: save });

  // Derive selected session and step from selection state
  const selectedSession = useMemo(
    () => (selection ? (steps.find((s) => s.id === selection.sessionId) ?? null) : null),
    [steps, selection],
  );

  const referenceCatalog = useMemo(
    () =>
      selectedSession
        ? buildReferenceCatalog({
            sessionId: selectedSession.id,
            steps: sortedSteps,
            workflow,
            assets,
            mcpServers,
            tools,
            skills,
            configItems,
          })
        : { items: [] as ReferenceItem[], bindings: new Map<string, IssueFix>() },
    [selectedSession, sortedSteps, workflow, assets, mcpServers, tools, skills, configItems],
  );
  const references = useMemo(
    () => ({ items: referenceCatalog.items, loading: catalogLoading }),
    [referenceCatalog, catalogLoading],
  );
  const sessionInputs = useMemo(
    () =>
      selectedSession ? availableInputs({ sessionId: selectedSession.id, steps: sortedSteps, workflow, assets }) : [],
    [selectedSession, sortedSteps, workflow, assets],
  );
  const sessionIssues = useMemo(
    () => (selectedSession ? issues.filter((issue) => issue.stepKey === stepKey(selectedSession.id)) : []),
    [issues, selectedSession],
  );

  const selectedSubStep = useMemo(() => {
    if (!selection || selection.mode !== 'step' || !selectedSession) return null;
    return selectedSession.subSteps.find((ss) => ss.id === selection.stepId) ?? null;
  }, [selection, selectedSession]);

  return (
    <>
      <Head title={project ? `${workflow.name} — ${project.name}` : `${workflow.name}`} />

      <div className={classes.builderLayout}>
        {readOnly && (
          <Alert
            icon={<IconInfoCircle size={16} />}
            color="blue"
            radius={0}
            style={{ flexShrink: 0, borderBottom: '1px solid var(--app-border-default)' }}
          >
            {archived
              ? 'This workflow is archived, so it is read-only. Restore it from the Archived list to edit it.'
              : project && !canExecute
                ? 'You have view access to this project, so its workflows are read-only.'
                : 'This is a company-level workflow. Copy it to your project to customize.'}
          </Alert>
        )}
        {project && draftOf && <DraftOfBanner projectId={project.id} draftOf={draftOf} />}
        {project && openDraft && <OpenDraftBanner projectId={project.id} workflowId={workflow.id} draft={openDraft} />}

        {/* ===== HEADER (AC3) ===== */}
        <div className={classes.builderHeader}>
          {/* The visible title is an editable input, so the document outline
              needs its own h1 — without it the builder has no heading at all. */}
          <h1 className="app-visually-hidden">{workflow.name || 'Untitled workflow'}</h1>
          {/* Row 1: back link | spacer | save chip | run button */}
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginBottom: 10 }}>
            <button
              type="button"
              onClick={() => router.visit(backPath)}
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                gap: 5,
                color: 'var(--text-3)',
                fontSize: 12,
                cursor: 'pointer',
                padding: '3px 6px',
                borderRadius: 4,
                border: '1px solid transparent',
                background: 'transparent',
                transition: 'all 0.12s',
                fontFamily: 'inherit',
              }}
              onMouseEnter={(e) => {
                const b = e.currentTarget;
                b.style.background = 'var(--border-mid, rgba(57,56,55,0.5))';
                b.style.borderColor = 'var(--border)';
                b.style.color = 'var(--text-2)';
              }}
              onMouseLeave={(e) => {
                const b = e.currentTarget;
                b.style.background = 'transparent';
                b.style.borderColor = 'transparent';
                b.style.color = 'var(--text-3)';
              }}
            >
              <IconArrowLeft size={13} /> Workflows
            </button>
            <div style={{ flex: 1 }} />
            <UnsavedChangesNotice visible={dirty} />
            {project && !readOnly && modelSuggestionsAvailable && (
              <Button
                size="compact-sm"
                variant="light"
                leftSection={<IconSparkles size={14} />}
                disabled={sortedSteps.length === 0}
                onClick={() => setSuggestOpen(true)}
              >
                Suggest models
              </Button>
            )}
            {project && (
              <HistoryButton
                projectId={project.id}
                versionableType="Workflow"
                versionableId={workflow.id}
                title={workflow.name}
                canRevert={!readOnly}
                // The editor holds a local draft seeded from the page's props; a plain
                // reload would refresh the props under it and leave the draft as it was.
                onReverted={() => router.visit(window.location.pathname, { preserveState: false })}
              />
            )}
            {project && !readOnly && !draftOf && !openDraft && (
              <EditInDraftButton projectId={project.id} workflowId={workflow.id} dirty={dirty} onLeave={leaveTo} />
            )}
            {project && !readOnly && (
              <Button
                size="compact-sm"
                leftSection={<IconDeviceFloppy size={14} />}
                disabled={!dirty}
                loading={saving}
                onClick={() => (activeTriggerCount > 0 ? setSavePromptOpen(true) : void save())}
              >
                Save
              </Button>
            )}
            {project && !readOnly && (
              <Tooltip
                label={
                  dirty
                    ? 'Save first — a run uses the saved workflow'
                    : 'Add instructions to at least one session to run'
                }
                disabled={canRun && !dirty}
              >
                <button
                  type="button"
                  disabled={!canRun || dirty}
                  onClick={() => setRunModalOpen(true)}
                  style={{
                    display: 'inline-flex',
                    alignItems: 'center',
                    gap: 4,
                    padding: '4px 12px',
                    borderRadius: 4,
                    fontFamily: 'inherit',
                    fontSize: 12,
                    fontWeight: 600,
                    cursor: canRun && !dirty ? 'pointer' : 'not-allowed',
                    border: canRun && !dirty ? '1px solid var(--accent-muted)' : '1px solid var(--border)',
                    background: canRun && !dirty ? 'var(--accent-dim)' : 'var(--bg-card)',
                    color: canRun && !dirty ? 'var(--accent-text)' : 'var(--text-3)',
                    marginLeft: 8,
                    transition: 'background 0.12s, border-color 0.12s',
                  }}
                >
                  <IconPlayerPlay size={12} /> {draftOf ? 'Test run' : 'Run'}
                </button>
              </Tooltip>
            )}
            {project && !readOnly && draftOf && (
              <DraftActions projectId={project.id} draftOf={draftOf} dirty={dirty} onLeave={leaveTo} />
            )}
          </div>

          {/* Row 2: editable title + scope tag */}
          <div style={{ display: 'flex', alignItems: 'flex-start' }}>
            <div style={{ flex: 1, minWidth: 0 }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginBottom: 2 }}>
                {readOnly ? (
                  <span
                    style={{
                      fontSize: 18,
                      fontWeight: 700,
                      color: 'var(--text-1)',
                      letterSpacing: '-0.02em',
                    }}
                  >
                    {workflow.name}
                  </span>
                ) : (
                  <TextInput
                    value={workflow.name}
                    onChange={(e) => updateWorkflowField('name', e.currentTarget.value)}
                    variant="unstyled"
                    classNames={{ input: classes.headerNameInput }}
                    placeholder="Workflow name…"
                    aria-label="Workflow name"
                  />
                )}
                <span
                  style={{
                    fontSize: 10,
                    fontWeight: 600,
                    letterSpacing: '0.05em',
                    textTransform: 'uppercase',
                    padding: '2px 8px',
                    borderRadius: 4,
                    border: '1px solid var(--border)',
                    background: 'var(--bg-card)',
                    color: 'var(--text-2)',
                    flexShrink: 0,
                    whiteSpace: 'nowrap',
                    lineHeight: 1.5,
                  }}
                >
                  {workflow.scopeIndicator}
                </span>
                {draftOf && (
                  <Badge color="yellow" variant="light" size="sm" style={{ flexShrink: 0 }}>
                    Draft
                  </Badge>
                )}
              </div>
              {/* Row 3: editable description */}
              {readOnly ? (
                workflow.description && (
                  <p style={{ margin: 0, fontSize: 13, color: 'var(--text-2)', lineHeight: 1.5 }}>
                    {workflow.description}
                  </p>
                )
              ) : (
                <textarea
                  value={workflow.description ?? ''}
                  onChange={(e) => updateWorkflowField('description', e.currentTarget.value)}
                  placeholder="Add a description…"
                  aria-label="Workflow description"
                  rows={1}
                  className={classes.headerDescInput}
                />
              )}
            </div>
          </div>
        </div>

        {/* ===== TAB BAR (AC4) ===== */}
        <div className={classes.builderTabBar}>
          {tabs.map((tab) => (
            <button
              key={tab.value}
              type="button"
              className={`${classes.builderTab} ${activeTab === tab.value ? classes.builderTabActive : ''}`}
              onClick={() => openTab(tab.value)}
            >
              {tab.label}
            </button>
          ))}
        </div>

        {/* ===== TAB CONTENT ===== */}
        <div className={classes.builderTabContent}>
          {/* Sessions Tab (AC5) */}
          {activeTab === 'sessions' && (
            <div className={classes.sessionsLayout}>
              {/* Tree nav */}
              <SessionTreeNav
                steps={sortedSteps}
                selection={selection}
                readOnly={readOnly}
                onSelectSession={(id) => setSelection({ mode: 'session', sessionId: id })}
                onSelectStep={(sessionId, stepId) => setSelection({ mode: 'step', sessionId, stepId })}
                onDeleteSession={(id) => setDeleteStepConfirm(id)}
                onDeleteStep={removeSubStep}
                onAddSession={createSession}
                onAddStep={addSubStep}
                onReorderSessions={reorderSessions}
                onReorderSteps={reorderSubSteps}
                problemCounts={problemCounts}
              />

              {/* Editor area */}
              <div className={classes.editorArea}>
                {selection && selectedSession ? (
                  selection.mode === 'session' ? (
                    <SessionEditorPanel
                      key={selectedSession.id}
                      step={selectedSession}
                      allSteps={sortedSteps}
                      agents={agents}
                      tools={tools}
                      toolGroups={toolGroups}
                      skills={skills}
                      mcpServers={mcpServers}
                      projectId={projectId}
                      workflowToolLimits={workflow.baseMCPToolLimits}
                      workflowPages={{ readIds: workflow.basePageIds ?? [], editIds: workflow.baseEditPageIds ?? [] }}
                      assets={assets}
                      repositories={repositories}
                      configItems={configItems}
                      awsOidcRoles={awsOidcRoles}
                      googleRoles={googleRoles}
                      azureRoles={azureRoles}
                      integrations={integrations}
                      trackers={trackers ?? []}
                      pages={pages ?? []}
                      pageChatEnableToolId={pageChatEnableToolId}
                      externalTrigger={externalTrigger}
                      agentModels={agentModels}
                      runners={runners}
                      readOnly={readOnly}
                      onFieldChange={(field, value) => updateStepField(selectedSession.id, field, value)}
                      onAssetSpecsChange={(field, specs) => handleAssetSpecsChange(selectedSession.id, field, specs)}
                      references={references}
                      onInsertReference={(item) => {
                        const binding = referenceCatalog.bindings.get(item.token);
                        if (binding) applyFix(selectedSession.id, binding);
                      }}
                      issues={sessionIssues}
                      fixLabel={fixLabel}
                      onFix={(fix) => applyFix(selectedSession.id, fix)}
                      available={sessionInputs}
                      onOutputRenamed={(before, after) => renameOutput(selectedSession.id, before, after)}
                    />
                  ) : selectedSubStep ? (
                    <StepEditorPanel
                      key={selectedSubStep.id}
                      step={selectedSubStep}
                      readOnly={readOnly}
                      onFieldChange={(field, value) =>
                        handleSubStepFieldChange(selectedSession.id, selectedSubStep.id, field, value)
                      }
                    />
                  ) : null
                ) : (
                  <div className={classes.emptyState}>
                    <Text style={{ fontSize: 48 }}>🔧</Text>
                    <Text size="lg" fw={600} style={{ color: 'var(--text-1)' }}>
                      {steps.length === 0 ? 'No sessions yet' : 'Select a session to configure'}
                    </Text>
                    <Text size="sm" style={{ color: 'var(--text-2)' }}>
                      {steps.length === 0
                        ? 'Add your first session to get started'
                        : 'Click on a session in the sidebar to edit its configuration'}
                    </Text>
                  </div>
                )}
              </div>
            </div>
          )}

          {/* Triggers Tab (AC6) */}
          {activeTab === 'triggers' && project && (
            <TriggersTab
              projectId={project.id}
              workflowId={workflow.id}
              columns={boardColumns ?? []}
              trackers={trackers ?? []}
              repositories={triggerRepositories ?? []}
              chatProviders={chatProviders ?? []}
              emailTriggersAvailable={emailTriggersAvailable ?? false}
              projectName={project.name}
              readOnly={readOnly}
            />
          )}

          {/* Base Resources Tab (AC7) */}
          {activeTab === 'base-resources' && (
            <BaseResourcesTab
              workflow={workflow}
              tools={tools}
              toolGroups={toolGroups}
              skills={skills}
              mcpServers={mcpServers}
              projectId={projectId}
              assets={assets}
              repositories={repositories}
              configItems={configItems}
              awsOidcRoles={awsOidcRoles}
              googleRoles={googleRoles}
              azureRoles={azureRoles}
              integrations={integrations}
              trackers={trackers ?? []}
              pages={pages ?? []}
              runners={runners}
              readOnly={readOnly}
              onWorkflowChange={updateWorkflowField}
            />
          )}

          {activeTab === 'runs' && project && (
            <RunsTab
              projectId={project.id}
              workflowId={workflow.id}
              isDraft={draftOf !== null}
              cableStream={runsCableStream}
            />
          )}
        </div>
      </div>

      {/* Delete session confirmation */}
      <Modal
        opened={deleteStepConfirm !== null}
        onClose={() => setDeleteStepConfirm(null)}
        title="Remove Session"
        centered
        size="sm"
      >
        <Text size="sm" mb="md">
          Remove this session? It goes when you save, and stays in the workflow&apos;s history.
        </Text>
        <Group justify="flex-end">
          <Button variant="outline" onClick={() => setDeleteStepConfirm(null)}>
            Cancel
          </Button>
          <Button color="red" onClick={() => deleteStepConfirm !== null && deleteSession(deleteStepConfirm)}>
            Remove
          </Button>
        </Group>
      </Modal>

      {project && (
        <SaveToLiveModal
          opened={savePromptOpen}
          onClose={() => setSavePromptOpen(false)}
          projectId={project.id}
          workflowId={workflow.id}
          triggerCount={activeTriggerCount}
          hasDraft={openDraft !== null}
          aggregate={() => aggregatePayload(workflow, sortedSteps)}
          onSaveToLive={() => {
            setSavePromptOpen(false);
            void save();
          }}
          onLeave={leaveTo}
        />
      )}

      {project && modelSuggestionsAvailable && (
        <ModelSuggestionsModal
          opened={suggestOpen}
          onClose={() => setSuggestOpen(false)}
          projectId={project.id}
          workflowId={workflow.id}
          workflowName={workflow.name}
          steps={sortedSteps}
          aggregate={() => aggregatePayload(workflow, sortedSteps)}
          runtimes={agentModels}
          defaultRuntime={defaultAgentRuntime ?? null}
          onApply={updateStepFields}
        />
      )}

      {project && (
        <RunWorkflowDrawer
          opened={runModalOpen}
          onClose={() => setRunModalOpen(false)}
          workflows={[
            {
              id: workflow.id,
              name: draftOf ? `${workflow.name} (draft)` : workflow.name,
              runnerId: workflow.runnerId ?? null,
              steps: steps.map((s) => ({
                id: s.id,
                name: s.name,
                position: s.position,
                allowNonInteractive: s.allowNonInteractive,
                dependsOnStepIds: s.dependsOnStepIds,
              })),
            },
          ]}
          initialWorkflowId={workflow.id}
          projectId={project.id}
          configuredAgents={configuredAgents}
          defaultAgentRuntime={defaultAgentRuntime}
          agentModels={agentModels}
          repositories={repositories}
          assets={assets}
          runners={runners}
        />
      )}
    </>
  );
};

setPageLayout(BuilderPage, persistentProjectLayout);

export default BuilderPage;

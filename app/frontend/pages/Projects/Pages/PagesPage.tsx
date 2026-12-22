import { Head, Link, router, usePage } from '@inertiajs/react';
import {
  Alert,
  Badge,
  Box,
  Button,
  Group,
  Modal,
  Select,
  Stack,
  Switch,
  Table,
  Tabs,
  Text,
  Textarea,
  TextInput,
} from '@mantine/core';
import { IconAlertCircle, IconBrowser, IconClipboardCheck, IconPlus } from '@tabler/icons-react';
import { useState } from 'react';

import type { Page, PageReview, Project } from '@/types/generated';

import { formatDateMedium } from 'shared/lib/formatDate';
import { useProjectPermissions } from 'shared/lib/hooks/useProjectPermissions';
import { plural, REVIEW_VERDICTS, SUBMISSION_VERDICTS } from 'shared/resources/reviews/reviewNotes';
import { companyProjectPagePath, companyProjectPagesPath, companyProjectReviewPath } from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';
import { StatusBadge } from 'shared/ui/StatusBadge';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

import { dayAfter, expiryParam } from './pageExpiry';
import { PageExpiryInput } from './PageExpiryInput';
import classes from './PagesPage.module.css';
import { chatStatus, pageState, SETUP_STEP_HINT, type SetupStep, stepOptions } from './pageStatus';
import { holdsTask } from './reviewOutcome';

type ReviewRow = PageReview & { reviewedByMe: boolean; visitorReviews: number; visitorVerdict: string | null };

const TABS = ['needs-review', 'all', 'reviewed'] as const;
type Tab = (typeof TABS)[number];
const isTab = (value: string | null): value is Tab => (TABS as readonly (string | null)[]).includes(value);

interface Props extends SharedProps {
  project: Project;
  pages: Page[];
  reviews: ReviewRow[];
  available: boolean;
  unavailableReason: string | null;
  steps?: SetupStep[];
  expiryDays: number;
}

interface NewPageForm {
  title: string;
  brief: string;
  setupStepId: string | null;
  chatEnabled: boolean;
  expiryDay: string | null;
}

const emptyForm = (expiryDays: number): NewPageForm => ({
  title: '',
  brief: '',
  setupStepId: null,
  chatEnabled: false,
  expiryDay: dayAfter(expiryDays),
});

function NewPageModal({
  opened,
  onClose,
  projectId,
  steps,
  expiryDays,
}: {
  opened: boolean;
  onClose: () => void;
  projectId: number;
  steps: SetupStep[];
  expiryDays: number;
}) {
  const [form, setForm] = useState<NewPageForm>(() => emptyForm(expiryDays));
  const [saving, setSaving] = useState(false);

  const close = () => {
    setForm(emptyForm(expiryDays));
    onClose();
  };

  const create = () => {
    if (!form.title.trim()) return;
    setSaving(true);
    router.post(
      companyProjectPagesPath(projectId),
      {
        title: form.title.trim(),
        brief: form.brief.trim(),
        setup_step_id: form.setupStepId ? Number(form.setupStepId) : null,
        chat_enabled: form.chatEnabled,
        expires_at: expiryParam(form.expiryDay),
      },
      { onSuccess: close, onFinish: () => setSaving(false) },
    );
  };

  return (
    <Modal opened={opened} onClose={close} title="New page" size="lg">
      <Stack gap="md">
        <TextInput
          label="Title"
          required
          value={form.title}
          onChange={(event) => {
            const title = event.currentTarget.value;
            setForm((f) => ({ ...f, title }));
          }}
        />
        <Textarea
          label="Brief"
          description="What the page is for and who its visitors are. The page agent reads it."
          autosize
          minRows={3}
          maxRows={8}
          value={form.brief}
          onChange={(event) => {
            const brief = event.currentTarget.value;
            setForm((f) => ({ ...f, brief }));
          }}
        />
        <Select
          label="Setup step"
          description={SETUP_STEP_HINT}
          placeholder={steps.length ? 'No step' : 'No workflow steps in this project'}
          data={stepOptions(steps)}
          value={form.setupStepId}
          onChange={(setupStepId) => setForm((f) => ({ ...f, setupStepId }))}
          searchable
          clearable
          disabled={steps.length === 0}
        />
        <Switch
          label="Turn chat on"
          description="The first message starts the agent. It runs as you."
          checked={form.chatEnabled}
          onChange={(event) => {
            const chatEnabled = event.currentTarget.checked;
            setForm((f) => ({ ...f, chatEnabled }));
          }}
        />
        <PageExpiryInput
          value={form.expiryDay}
          onChange={(expiryDay) => setForm((f) => ({ ...f, expiryDay }))}
          defaultDays={expiryDays}
        />
        <Group justify="flex-end">
          <Button variant="default" onClick={close}>
            Cancel
          </Button>
          <Button onClick={create} loading={saving} disabled={!form.title.trim()}>
            Create page
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
}

function visitorLine({ visitorReviews, visitorVerdict }: ReviewRow): string | null {
  if (visitorReviews === 0) return null;
  const verdict = visitorVerdict && visitorVerdict !== 'none' ? SUBMISSION_VERDICTS[visitorVerdict]?.label : null;
  return `${plural(visitorReviews, 'visitor review')}${verdict ? `: ${verdict}` : ''}`;
}

function ReviewItem({ projectId, review, canReview }: { projectId: number; review: ReviewRow; canReview: boolean }) {
  const isOpen = review.state === 'open';
  const verdict = review.verdict ? REVIEW_VERDICTS[review.verdict] : null;
  const href = companyProjectReviewPath(projectId, review.id);
  const meta = [
    `Version ${review.pageVersion}`,
    review.boardTaskNumber !== null && `${isOpen && holdsTask(review) ? 'holds ' : ''}task #${review.boardTaskNumber}`,
    visitorLine(review),
    review.requestedByName && `asked by ${review.requestedByName}`,
    isOpen ? formatDateMedium(review.createdAt) : review.closedAt && `closed ${formatDateMedium(review.closedAt)}`,
  ].filter(Boolean);

  return (
    <Group component="li" justify="space-between" wrap="nowrap" gap="md" py="sm" px="md" className={classes.reviewRow}>
      <Stack gap={2} style={{ minWidth: 0 }}>
        <Text component={Link} href={href} size="sm" fw={600} c="var(--app-text-primary)">
          {review.pageTitle}
        </Text>
        <Text size="xs" c="dimmed">
          {meta.join(' · ')}
        </Text>
      </Stack>
      <Group gap="xs" wrap="nowrap" style={{ flexShrink: 0 }}>
        {review.reviewedByMe && (
          <Badge size="sm" variant="light" color="gray" tt="none">
            You reviewed it
          </Badge>
        )}
        {!isOpen && (
          <StatusBadge tone={verdict?.tone} state="completed">
            {verdict?.label}
          </StatusBadge>
        )}
        {isOpen && (
          <Button component={Link} href={href} variant="default" size="xs" aria-label={`Review ${review.pageTitle}`}>
            {canReview ? 'Review' : 'Open'}
          </Button>
        )}
      </Group>
    </Group>
  );
}

const PagesPage = () => {
  const { project, pages, reviews, available, unavailableReason, steps, expiryDays } = usePage<Props>().props;
  const { canExecute } = useProjectPermissions();
  const [creating, setCreating] = useState(false);
  const open = reviews.filter((review) => review.state === 'open');
  const closed = reviews.filter((review) => review.state !== 'open');
  const [tab, setTab] = useState<Tab>(() => {
    const asked = new URLSearchParams(window.location.search).get('tab');
    if (isTab(asked)) return asked;
    return open.length > 0 ? 'needs-review' : 'all';
  });
  const listed = tab === 'needs-review' ? open : closed;
  const empty =
    tab === 'needs-review'
      ? {
          title: 'Nothing needs a review',
          description: 'A workflow step or a session asks for one on a page with the request_review tool.',
        }
      : { title: 'No reviews yet', description: 'A review is listed here once it is closed.' };

  return (
    <>
      <Head title={`Pages — ${project.name}`} />
      <Box>
        <PageHeader
          title="Pages"
          subtitle="HTML pages served on the pages domain, behind a password or in Flow only. With chat on, a page agent answers visitors and redraws the page."
          actions={
            canExecute && (
              <Button leftSection={<IconPlus size={16} />} onClick={() => setCreating(true)} disabled={!available}>
                New page
              </Button>
            )
          }
        />

        {!available && (
          <Alert icon={<IconAlertCircle size={16} />} color="yellow" title="Pages are not available" mb="md">
            {unavailableReason ?? 'Pages are off on this installation.'}
          </Alert>
        )}

        <Tabs value={tab} onChange={(value) => isTab(value) && setTab(value)} mb="md">
          <Tabs.List>
            <Tabs.Tab value="needs-review">Needs review · {open.length}</Tabs.Tab>
            <Tabs.Tab value="all">All pages · {pages.length}</Tabs.Tab>
            <Tabs.Tab value="reviewed">Reviewed · {closed.length}</Tabs.Tab>
          </Tabs.List>
        </Tabs>

        {tab !== 'all' && listed.length === 0 && (
          <Box className={classes.card}>
            <EmptyState icon={<IconClipboardCheck size={22} />} title={empty.title} description={empty.description} />
          </Box>
        )}
        {tab !== 'all' && listed.length > 0 && (
          <ul className={classes.card} aria-label={tab === 'needs-review' ? 'Needs review' : 'Reviewed'}>
            {listed.map((review) => (
              <ReviewItem key={review.id} projectId={project.id} review={review} canReview={canExecute} />
            ))}
          </ul>
        )}
        {tab === 'all' && pages.length === 0 && (
          <Box className={classes.card}>
            <EmptyState
              icon={<IconBrowser size={22} />}
              title="No pages yet"
              description="Create one here, or let a workflow step publish one with the page_create tool."
            />
          </Box>
        )}
        {tab === 'all' && pages.length > 0 && (
          <ResourceTableShell minWidth={820}>
            <Table verticalSpacing="sm" highlightOnHover>
              <Table.Thead>
                <Table.Tr>
                  <ResourceTh>Page</ResourceTh>
                  <ResourceTh>Chat</ResourceTh>
                  <ResourceTh>Runs as</ResourceTh>
                  <ResourceTh>Version</ResourceTh>
                  <ResourceTh>Expires</ResourceTh>
                  <ResourceTh>State</ResourceTh>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {pages.map((page) => {
                  const chat = chatStatus(page);
                  const state = pageState(page);
                  return (
                    <Table.Tr key={page.id}>
                      <Table.Td>
                        <Stack gap={2}>
                          <Text
                            component={Link}
                            href={companyProjectPagePath(project.id, page.id)}
                            size="sm"
                            fw={600}
                            c="var(--app-text-primary)"
                          >
                            {page.title}
                          </Text>
                          {page.setupStepName && (
                            <Text size="xs" c="dimmed">
                              {page.setupStepName}
                            </Text>
                          )}
                          {!page.passwordAccess && (
                            <Text size="xs" c="dimmed">
                              Opens in Flow only
                            </Text>
                          )}
                          {page.sharedWithCompany && (
                            <Text size="xs" c="dimmed">
                              Shared with the company
                            </Text>
                          )}
                        </Stack>
                      </Table.Td>
                      <Table.Td>
                        <StatusBadge tone={chat.tone}>{chat.label}</StatusBadge>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{page.ownerName ?? '—'}</Text>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{page.latestVersion > 0 ? `v${page.latestVersion}` : '—'}</Text>
                      </Table.Td>
                      <Table.Td>
                        <Text size="sm">{page.expiresAt ? formatDateMedium(page.expiresAt) : 'Never'}</Text>
                      </Table.Td>
                      <Table.Td>
                        <StatusBadge tone={state.tone}>{state.label}</StatusBadge>
                      </Table.Td>
                    </Table.Tr>
                  );
                })}
              </Table.Tbody>
            </Table>
          </ResourceTableShell>
        )}

        <NewPageModal
          opened={creating}
          onClose={() => setCreating(false)}
          projectId={project.id}
          steps={steps ?? []}
          expiryDays={expiryDays}
        />
      </Box>
    </>
  );
};

setPageLayout(PagesPage, persistentProjectLayout);

export default PagesPage;

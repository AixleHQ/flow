import { Head, Link, usePage } from '@inertiajs/react';
import { Anchor, Card, Group, SegmentedControl, SimpleGrid, Stack, Text, TextInput } from '@mantine/core';
import { useDebouncedValue } from '@mantine/hooks';
import { IconBuildingCommunity, IconSearch } from '@tabler/icons-react';
import { useMemo, useState } from 'react';

import { AuthLayout } from 'layouts/AuthLayout';

import { formatDateMedium } from 'shared/lib/formatDate';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';

import { KindBadge } from './components/KindBadge';
import { describeIncludes, KIND_LABELS, templatePath, type TemplateKind, type TemplateSummary } from './types';

interface Props {
  [key: string]: unknown;
  templates: TemplateSummary[];
}

const CompanyTemplatesIndex = () => {
  const { templates } = usePage<Props>().props;
  const [search, setSearch] = useState('');
  const [kind, setKind] = useState<string>('all');
  const [debouncedSearch] = useDebouncedValue(search, 200);

  const kinds = useMemo(() => [...new Set(templates.map((t) => t.kind))] as TemplateKind[], [templates]);

  const filtered = useMemo(() => {
    const query = debouncedSearch.trim().toLowerCase();
    return templates.filter(
      (t) =>
        (kind === 'all' || t.kind === kind) &&
        (!query || t.name.toLowerCase().includes(query) || t.summary?.toLowerCase().includes(query)),
    );
  }, [templates, kind, debouncedSearch]);

  return (
    <AuthLayout>
      <Head title="Company templates" />
      <PageHeader
        title="Company templates"
        meta={
          <Text size="sm" c="var(--app-text-tertiary)">
            {templates.length} {templates.length === 1 ? 'template' : 'templates'}
          </Text>
        }
        subtitle="Templates published by people in this company. Anyone here can install them into the company's projects; secrets and connections stay with each project."
        mb={24}
      />

      {templates.length > 0 && (
        <Group mb="lg" gap="md" wrap="wrap">
          <TextInput
            placeholder="Search templates"
            aria-label="Search templates"
            leftSection={<IconSearch size={16} />}
            value={search}
            onChange={(e) => setSearch(e.currentTarget.value)}
            w={320}
          />
          {kinds.length > 1 && (
            <SegmentedControl
              value={kind}
              onChange={setKind}
              aria-label="Template kind"
              data={[{ value: 'all', label: 'All' }, ...kinds.map((k) => ({ value: k, label: KIND_LABELS[k] }))]}
            />
          )}
        </Group>
      )}

      {filtered.length === 0 ? (
        <EmptyState
          icon={<IconBuildingCommunity size={22} />}
          title={templates.length === 0 ? 'No company templates yet' : 'No templates match'}
          description={
            templates.length === 0
              ? 'Publish one from a project: Publish as template on a workflow, or ask your agent to publish a template.'
              : 'Try another word or kind.'
          }
        />
      ) : (
        <SimpleGrid cols={{ base: 1, sm: 2, lg: 3 }} spacing="md">
          {filtered.map((template) => (
            <Card key={template.identifier} withBorder padding="lg" radius="md">
              <Stack gap="xs" h="100%">
                <Group gap="xs">
                  <KindBadge kind={template.kind} />
                  <Anchor component={Link} href={templatePath(template)} fw={600} c="var(--app-text-primary)">
                    {template.name}
                  </Anchor>
                </Group>
                {template.summary && (
                  <Text size="sm" c="var(--app-text-secondary)" lineClamp={3}>
                    {template.summary}
                  </Text>
                )}
                <Text size="xs" ff="var(--app-font-mono)" c="var(--app-text-secondary)">
                  {describeIncludes(template.includes)}
                </Text>
                <Text size="xs" c="var(--app-text-tertiary)" mt="auto" pt="xs">
                  v{template.version}
                  {template.publishedBy && ` · ${template.publishedBy}`}
                  {template.publishedAt && ` · ${formatDateMedium(template.publishedAt)}`}
                </Text>
              </Stack>
            </Card>
          ))}
        </SimpleGrid>
      )}
    </AuthLayout>
  );
};

export default CompanyTemplatesIndex;

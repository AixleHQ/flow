import { Head, usePage } from '@inertiajs/react';
import { Anchor, Box, Group, Stack, Table, Text, Tooltip } from '@mantine/core';
import { IconBrowser, IconExternalLink } from '@tabler/icons-react';

import type { CompanySharedPage } from '@/types/generated';
import { AuthLayout } from 'layouts/AuthLayout';

import { formatDateMedium } from 'shared/lib/formatDate';
import { openCompanyPagePath } from 'shared/routes';
import type { SharedProps } from 'shared/ui';
import { EmptyState } from 'shared/ui/EmptyState';
import { PageHeader } from 'shared/ui/PageHeader';
import { ResourceTableShell, ResourceTh } from 'shared/ui/ResourceTable';

interface Props extends SharedProps {
  pages: CompanySharedPage[];
}

function PageTitle({ page }: { page: CompanySharedPage }) {
  if (page.unavailableReason) {
    return (
      <Tooltip label={page.unavailableReason} events={{ hover: true, focus: true, touch: true }} withArrow>
        <Text
          size="sm"
          fw={600}
          c="dimmed"
          tabIndex={0}
          aria-disabled
          style={{ cursor: 'not-allowed', alignSelf: 'flex-start' }}
        >
          {page.title}
        </Text>
      </Tooltip>
    );
  }

  return (
    <Anchor
      href={openCompanyPagePath(page.id)}
      target="_blank"
      rel="noopener noreferrer"
      size="sm"
      fw={600}
      c="var(--app-text-primary)"
    >
      <Group gap={4} wrap="nowrap" component="span">
        {page.title}
        <IconExternalLink size={14} aria-hidden />
      </Group>
    </Anchor>
  );
}

const CompanyPagesIndex = () => {
  const { pages } = usePage<Props>().props;

  return (
    <AuthLayout>
      <Head title="Pages" />
      <Box>
        <PageHeader
          title="Pages"
          subtitle="Pages that projects share with the whole company. A page opens in a new tab on the pages domain, to read; its chat and reviews stay in its project."
        />

        {pages.length === 0 ? (
          <Box
            style={{
              border: '1px solid var(--app-border-default)',
              borderRadius: 'var(--mantine-radius-md)',
              backgroundColor: 'var(--app-bg-paper)',
            }}
          >
            <EmptyState
              icon={<IconBrowser size={22} />}
              title="No shared pages yet"
              description="A project member shares a page with the company from the page's settings. It then shows up here for everyone in the company."
            />
          </Box>
        ) : (
          <ResourceTableShell minWidth={720}>
            <Table verticalSpacing="sm" highlightOnHover>
              <Table.Thead>
                <Table.Tr>
                  <ResourceTh>Page</ResourceTh>
                  <ResourceTh>Project</ResourceTh>
                  <ResourceTh>Updated</ResourceTh>
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {pages.map((page) => (
                  <Table.Tr key={page.id} style={page.unavailableReason ? { opacity: 0.6 } : undefined}>
                    <Table.Td>
                      <Stack gap={2}>
                        <PageTitle page={page} />
                        {page.brief && (
                          <Text size="xs" c="dimmed" lineClamp={2}>
                            {page.brief}
                          </Text>
                        )}
                      </Stack>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{page.projectName}</Text>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{formatDateMedium(page.updatedAt)}</Text>
                    </Table.Td>
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </ResourceTableShell>
        )}
      </Box>
    </AuthLayout>
  );
};

export default CompanyPagesIndex;

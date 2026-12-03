import { Badge, Checkbox, Group, ScrollArea, Stack, Text } from '@mantine/core';
import type { ReactNode } from 'react';

import { AZURE_CAPABILITIES, type AzureDevopsProject } from './azureDevopsShared';

export const AzureCapabilityChecklist = ({
  value,
  onChange,
}: {
  value: string[];
  onChange: (value: string[]) => void;
}) => (
  <Checkbox.Group
    label="What agents may do"
    description="Unticking one stops Aixle sending that kind of request at all. Azure still decides separately whether the identity is permitted."
    value={value}
    onChange={onChange}
  >
    <Stack gap={6} mt="xs">
      {AZURE_CAPABILITIES.map((capability) => (
        <Checkbox
          key={capability.value}
          value={capability.value}
          label={
            <span>
              {capability.label}{' '}
              <Text component="span" fz={12} c="dimmed">
                — {capability.hint}
              </Text>
            </span>
          }
        />
      ))}
    </Stack>
  </Checkbox.Group>
);

// Every project is a row of its own, so all of them can be read at a glance
// rather than found by searching a dropdown.
export const AzureProjectChecklist = ({
  projects,
  value,
  onChange,
  description,
  marks,
}: {
  projects: AzureDevopsProject[];
  value: string[];
  onChange: (value: string[]) => void;
  description: ReactNode;
  marks?: (project: AzureDevopsProject) => { badge?: string; note?: string };
}) => (
  <Checkbox.Group label="Azure projects" description={description} value={value} onChange={onChange}>
    <ScrollArea.Autosize mah={280} mt="xs" type="auto">
      <Stack gap={8}>
        {projects.map((project) => {
          const mark = marks?.(project) ?? {};
          return (
            <Checkbox
              key={project.id}
              value={project.id}
              label={
                <Group gap={6} wrap="nowrap">
                  <span>{project.name}</span>
                  {mark.badge && (
                    <Badge size="xs" variant="light" color="yellow" tt="none">
                      {mark.badge}
                    </Badge>
                  )}
                </Group>
              }
              description={mark.note}
            />
          );
        })}
      </Stack>
    </ScrollArea.Autosize>
  </Checkbox.Group>
);

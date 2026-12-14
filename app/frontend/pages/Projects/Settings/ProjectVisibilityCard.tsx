import { router } from '@inertiajs/react';
import { Card, Text } from '@mantine/core';
import { modals } from '@mantine/modals';
import { notifications } from '@mantine/notifications';
import { IconEye } from '@tabler/icons-react';

import { ProjectVisibilityPicker } from 'shared/components/ProjectVisibilityPicker';
import { type ProjectVisibility, projectVisibilityLabel } from 'shared/lib/projectVisibility';
import { companyProjectSettingsPath } from 'shared/routes';

import classes from './SettingsPage.module.css';

const CONSEQUENCES: Record<ProjectVisibility, string> = {
  company_admins: "The company's admins and owners will be able to open this project.",
  company_owners: "Only the company's owners and the project's members will see this project. Admins lose access.",
  private:
    "Only you will see this project. The company's admins and owners lose access, and nobody can be added as a member.",
};

interface ProjectVisibilityCardProps {
  projectId: number;
  visibility: ProjectVisibility;
  canChange: boolean;
  hasMembers: boolean;
}

export const ProjectVisibilityCard = ({ projectId, visibility, canChange, hasMembers }: ProjectVisibilityCardProps) => {
  const change = (next: ProjectVisibility) => {
    if (next === visibility) return;

    modals.openConfirmModal({
      title: `Make the project visible to: ${projectVisibilityLabel(next)}?`,
      children: <Text size="sm">{CONSEQUENCES[next]}</Text>,
      labels: { confirm: 'Change', cancel: 'Cancel' },
      onConfirm: () =>
        router.patch(
          companyProjectSettingsPath(projectId),
          { project: { visibility: next } },
          {
            preserveScroll: true,
            onError: (errors) =>
              notifications.show({ message: errors.visibility ?? 'Visibility was not changed', color: 'red' }),
          },
        ),
    });
  };

  return (
    <Card p={22} withBorder radius={8}>
      <div className={classes.secLabel}>
        <IconEye size={14} className={classes.secLabelIcon} />
        Visibility
      </div>
      <ProjectVisibilityPicker
        value={visibility}
        onChange={change}
        disabled={!canChange}
        privateBlockedReason={hasMembers ? 'Remove the project’s members first: a private project has none.' : null}
        description={
          canChange ? 'The project’s owner always sees it.' : 'Only the project’s owner can change who sees it.'
        }
      />
    </Card>
  );
};

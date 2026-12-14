import type Project from 'types/generated/Project';

export type ProjectVisibility = Project['visibility'];

export const PROJECT_VISIBILITY_OPTIONS: { value: ProjectVisibility; label: string; description: string }[] = [
  {
    value: 'company_admins',
    label: 'Company admins',
    description: "The company's admins and owners, and the project's members.",
  },
  {
    value: 'company_owners',
    label: 'Company owners',
    description: "The company's owners and the project's members. Admins don't see it.",
  },
  {
    value: 'private',
    label: 'Only me',
    description: "Nobody else, not even the company's admins and owners. A private project has no members.",
  },
];

export const projectVisibilityLabel = (visibility: ProjectVisibility) =>
  PROJECT_VISIBILITY_OPTIONS.find((option) => option.value === visibility)?.label ?? visibility;

import { Radio, Stack } from '@mantine/core';

import { PROJECT_VISIBILITY_OPTIONS, type ProjectVisibility } from 'shared/lib/projectVisibility';

interface ProjectVisibilityPickerProps {
  value: ProjectVisibility;
  onChange: (value: ProjectVisibility) => void;
  disabled?: boolean;
  /** Why "Only me" cannot be picked, when it cannot. */
  privateBlockedReason?: string | null;
  label?: string;
  description?: string;
}

export const ProjectVisibilityPicker = ({
  value,
  onChange,
  disabled = false,
  privateBlockedReason = null,
  label = 'Who sees this project',
  description = 'You always see your own project.',
}: ProjectVisibilityPickerProps) => (
  <Radio.Group
    label={label}
    description={description}
    value={value}
    onChange={(next) => onChange(next as ProjectVisibility)}
  >
    <Stack gap="xs" mt="xs">
      {PROJECT_VISIBILITY_OPTIONS.map((option) => {
        const blocked = option.value === 'private' && value !== 'private' && Boolean(privateBlockedReason);
        return (
          <Radio
            key={option.value}
            value={option.value}
            label={option.label}
            description={blocked ? privateBlockedReason : option.description}
            disabled={disabled || blocked}
          />
        );
      })}
    </Stack>
  </Radio.Group>
);

import { Group, NumberInput, Text } from '@mantine/core';

export type WorkerLimitField = 'guaranteed' | 'max';

interface WorkerLimitsFieldsProps {
  guaranteed: string;
  max: string;
  /** What the project runs at most with no maximum of its own. */
  defaultCap?: number | null;
  /** A reservation saved before the two numbers were separate, kept as both. */
  setBeforeSplit?: boolean;
  errors: Partial<Record<WorkerLimitField, string>>;
  onChange: (field: WorkerLimitField, value: string) => void;
}

const asField = (value: string | number) => (value === '' || value == null ? '' : String(value));

/** A project's Guaranteed workers and Max at once, set apart (docs/design/worker-priorities.md §4.1). */
export const WorkerLimitsFields = ({
  guaranteed,
  max,
  defaultCap,
  setBeforeSplit,
  errors,
  onChange,
}: WorkerLimitsFieldsProps) => {
  const all = defaultCap != null ? `All (${defaultCap})` : 'All';

  return (
    <>
      <Group grow align="flex-start">
        <NumberInput
          label="Guaranteed workers"
          description="Kept for this project even while it is idle, out of the company's workers. Leave empty for none."
          placeholder="None"
          min={1}
          allowDecimal={false}
          allowNegative={false}
          value={guaranteed}
          error={errors.guaranteed}
          onChange={(v) => onChange('guaranteed', asField(v))}
        />
        <NumberInput
          label="Max at once"
          description="The most this project runs at once. It takes nothing from other projects. Leave empty for all."
          placeholder={all}
          min={1}
          allowDecimal={false}
          allowNegative={false}
          value={max}
          error={errors.max}
          onChange={(v) => onChange('max', asField(v))}
        />
      </Group>
      {setBeforeSplit && (
        <Text size="xs" c="dimmed" mt={6}>
          Set before guaranteed and max were separate, so these workers are kept for this project even while it is idle.
          Clear Guaranteed workers if it only needed to run more at once.
        </Text>
      )}
    </>
  );
};

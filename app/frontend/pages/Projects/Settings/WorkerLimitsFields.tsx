import { Group, NumberInput, Text } from '@mantine/core';

export interface WorkerLimits {
  guaranteedSessions?: number | null;
  maxSessions: number | null;
  /** What the project runs at most with no maximum of its own. */
  defaultCap?: number;
  /** A reservation saved before the two numbers were separate, kept as both. */
  setBeforeSplit?: boolean;
  canManage: boolean;
}

export type WorkerLimitField = 'guaranteed' | 'max';

interface WorkerLimitsFieldsProps {
  limits: WorkerLimits;
  guaranteed: string;
  max: string;
  errors: Partial<Record<WorkerLimitField, string>>;
  onChange: (field: WorkerLimitField, value: string) => void;
}

const asField = (value: string | number) => (value === '' || value == null ? '' : String(value));

export const WorkerLimitsFields = ({ limits, guaranteed, max, errors, onChange }: WorkerLimitsFieldsProps) => {
  const all = limits.defaultCap != null ? `All (${limits.defaultCap})` : 'All';

  if (!limits.canManage) {
    return (
      <>
        <Text size="sm" fw={500} mb={4}>
          Workers
        </Text>
        <Text size="sm">
          Guaranteed: {limits.guaranteedSessions ?? 'none'} · Max at once: {limits.maxSessions ?? all.toLowerCase()}
          <Text span size="xs" c="dimmed" ml={6}>
            only a company admin can change these
          </Text>
        </Text>
      </>
    );
  }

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
      {limits.setBeforeSplit && (
        <Text size="xs" c="dimmed" mt={6}>
          Set before guaranteed and max were separate, so these workers are kept for this project even while it is idle.
          Clear Guaranteed workers if it only needed to run more at once.
        </Text>
      )}
    </>
  );
};

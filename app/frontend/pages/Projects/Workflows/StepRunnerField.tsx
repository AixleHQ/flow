import { Alert } from '@mantine/core';

import type { RunnerSummary } from '@/types/generated';

import { useFeatureFlag } from 'shared/lib/hooks/useFeatureFlag';
import { RunnerCredentialNote, RunnerSelect } from 'shared/resources/runners/runnerChoice';
import { runnerUnusableReason } from 'shared/resources/runners/runnerCopy';

interface StepRunnerFieldProps {
  runners: RunnerSummary[];
  runnerId: number | null;
  readOnly: boolean;
  onChange: (runnerId: number | null) => void;
}

/**
 * The runner one step runs on (DESIGN.md §3.3). Left empty, the step takes the run's runner: the
 * workflow's, or the one picked at launch. A runner the step names always wins over both. One that can
 * no longer be used stays selected and is warned about, as on the workflow: the reference is never
 * cleared, and the step fails at launch with the runner's name (§3.4). Names who operates the selected runner,
 * since each step sends the launching user's agent credential to its own runner (§9.2). Renders nothing without the flag.
 */
export function StepRunnerField({ runners, runnerId, readOnly, onChange }: StepRunnerFieldProps) {
  const externalRunners = useFeatureFlag('externalRunners');
  if (!externalRunners) return null;

  const selected = runners.find((runner) => runner.id === runnerId);
  const unusable =
    runnerId == null
      ? null
      : selected
        ? runnerUnusableReason(selected)
        : 'This runner is not available to this project.';

  return (
    <div>
      <RunnerSelect
        label="Runner"
        hostedLabel="The run's runner (default)"
        description="Where this session runs, whatever runner the workflow or the launch picked."
        runners={runners}
        value={runnerId}
        onChange={onChange}
        disabled={readOnly}
      />
      <RunnerCredentialNote runner={selected} subject="The agent login of whoever launches this workflow" />
      {unusable && (
        <Alert color="yellow" variant="light" mt="xs" p="xs">
          {unusable} This session fails when it starts until you pick another runner or the runner is usable again.
        </Alert>
      )}
    </div>
  );
}

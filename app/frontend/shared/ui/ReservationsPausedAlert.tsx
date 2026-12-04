import { Alert } from '@mantine/core';
import { IconPlayerPause } from '@tabler/icons-react';

interface ReservationsPausedAlertProps {
  /** Every project's reservation added up. */
  reserved: number;
  /** What the company may run right now. */
  workers: number;
  /** A project's guarantee and its max are set apart, so the alert speaks of guarantees. */
  split?: boolean;
}

const workersLabel = (count: number) => `${count} ${count === 1 ? 'worker' : 'workers'}`;

export const ReservationsPausedAlert = ({ reserved, workers, split = false }: ReservationsPausedAlertProps) =>
  split ? (
    <Alert color="yellow" icon={<IconPlayerPause size={16} />} title="Project guarantees are paused">
      Projects are guaranteed {workersLabel(reserved)}, more than the company&rsquo;s {workersLabel(workers)}. Until
      they fit, no guarantee is kept: every project shares the {workersLabel(workers)}, each up to its own max. Lower
      the guarantees or add workers to bring them back.
    </Alert>
  ) : (
    <Alert color="yellow" icon={<IconPlayerPause size={16} />} title="Project reservations are paused">
      Projects reserve {workersLabel(reserved)}, more than the company&rsquo;s {workersLabel(workers)}. Until they fit,
      no reservation is kept: every project shares the {workersLabel(workers)}, and a reserved number only caps its own
      project. Lower the reservations or add workers to bring them back.
    </Alert>
  );

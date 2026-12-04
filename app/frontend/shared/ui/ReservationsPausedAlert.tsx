import { Alert } from '@mantine/core';
import { IconPlayerPause } from '@tabler/icons-react';

interface ReservationsPausedAlertProps {
  /** Every project's reservation added up. */
  reserved: number;
  /** What the company may run right now. */
  workers: number;
}

const workersLabel = (count: number) => `${count} ${count === 1 ? 'worker' : 'workers'}`;

export const ReservationsPausedAlert = ({ reserved, workers }: ReservationsPausedAlertProps) => (
  <Alert color="yellow" icon={<IconPlayerPause size={16} />} title="Project reservations are paused">
    Projects reserve {workersLabel(reserved)}, more than the company&rsquo;s {workersLabel(workers)}. Until they fit, no
    reservation is kept: every project shares the {workersLabel(workers)}, and a reserved number only caps its own
    project. Lower the reservations or add workers to bring them back.
  </Alert>
);

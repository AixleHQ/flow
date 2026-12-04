/**
 * What to tell a person whose session is not up yet.
 *
 * A session stays in `queued` from the moment its row is written until the
 * container workflow's first activity starts it — right through dispatch — so
 * that state covers both "nobody has a slot for you" and "your slot is granted,
 * the container is coming up". Two screens read it as the first meaning and
 * said so: an authentication session that was granted its slot in one second
 * spent its whole launch telling the user to wait for capacity, with the user's
 * own limit nowhere near full. A launch that failed outright said the same
 * thing, forever.
 *
 * `launchPhase` (SessionAdmission#launch_phase) is the fact that separates them,
 * and this module is the single place that turns it into words.
 */

export type LaunchPhase =
  | 'queued_for_slot'
  | 'starting'
  | 'cluster_capacity'
  | 'namespace_quota'
  | 'runner_capacity'
  | 'runner_provisioning'
  | 'running';

/** True only when the session really is behind other sessions in its pool. */
export function isWaitingForSlot(phase: string | null | undefined): boolean {
  return phase === 'queued_for_slot';
}

/** True when the cluster, not the pool, is what has no room. */
export function isWaitingForCluster(phase: string | null | undefined): boolean {
  return phase === 'cluster_capacity' || phase === 'namespace_quota';
}

/** True when every machine of the session's external runner is busy. */
export function isWaitingForRunner(phase: string | null | undefined): boolean {
  return phase === 'runner_capacity';
}

/** True when the platform is building the session's environment on a provisioned runner. */
export function isWaitingForProvisioning(phase: string | null | undefined): boolean {
  return phase === 'runner_provisioning';
}

/**
 * The headline for a session that is not up yet. `kind` only changes the noun:
 * an authentication session is not "a session" to the person who started it.
 */
export function launchWaitMessage(
  phase: string | null | undefined,
  kind: 'session' | 'authentication' = 'session',
): string {
  if (isWaitingForSlot(phase)) return 'Waiting for a free session slot';
  if (isWaitingForCluster(phase)) return 'Waiting for cluster capacity';
  // The launch error under the headline names the runner and how many machines are busy.
  if (isWaitingForRunner(phase)) return 'Waiting for a free machine';
  // The launch error under the headline says what the platform is doing.
  if (isWaitingForProvisioning(phase)) return 'Starting a workspace';

  return kind === 'authentication' ? 'Starting authentication session…' : 'Starting session…';
}

/**
 * Why a queued session waits and where it stands, where we host
 * (SessionAdmissionForecast). Absent elsewhere, and from a page an older pod served.
 */
export interface AdmissionWait {
  /**
   * `company_full`, `project_max` or `guaranteed_elsewhere`; null for a session the
   * queue starts the next time it runs.
   */
  cause: string | null;
  position: number;
  /** What the company may run; null when it has no limit. */
  workers: number | null;
  projectMax: number | null;
}

/** The cause in words, or null when there is none to name. */
export function admissionWaitCause(wait: AdmissionWait | null | undefined): string | null {
  switch (wait?.cause) {
    case 'company_full':
      if (wait.workers == null) return null;
      return wait.workers === 1 ? 'Your one worker is busy' : `All ${wait.workers} of your workers are busy`;
    case 'project_max':
      return wait.projectMax != null ? `This project runs at most ${wait.projectMax} at once` : null;
    case 'guaranteed_elsewhere':
      return 'The free workers are guaranteed to other projects';
    default:
      return null;
  }
}

/** 1st, 2nd, 3rd, 4th … 11th, 12th, 13th, 21st. */
export function ordinal(n: number): string {
  const teen = n % 100 >= 11 && n % 100 <= 13;
  const suffix = teen ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' } as Record<number, string>)[n % 10] || 'th';
  return `${n}${suffix}`;
}

export const inLine = (wait: AdmissionWait) => `${ordinal(wait.position)} in line`;

/** The cause and the place on one line: "All 4 of your workers are busy · 3rd in line". */
export function admissionWaitLine(wait: AdmissionWait | null | undefined): string | null {
  if (!wait) return null;
  return [admissionWaitCause(wait), inLine(wait)].filter(Boolean).join(' · ');
}

/** How long since `since`, for a person: "less than a minute", "42 minutes", "2 h 5 min". */
export function waitedFor(since: string, now: number = Date.now()): string {
  const minutes = Math.floor(Math.max(0, now - new Date(since).getTime()) / 60000);
  if (minutes < 1) return 'less than a minute';
  if (minutes < 60) return `${minutes} ${minutes === 1 ? 'minute' : 'minutes'}`;
  return `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}

/** The same, short, for a table cell: "<1 min", "9 min", "2 h 5 min". */
export function shortWait(since: string, now: number = Date.now()): string {
  const minutes = Math.floor(Math.max(0, now - new Date(since).getTime()) / 60000);
  if (minutes < 1) return '<1 min';
  if (minutes < 60) return `${minutes} min`;
  return `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}

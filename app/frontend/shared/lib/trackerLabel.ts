/** What a picker needs to name a tracker: both the builder's and the new-session form's rows have it. */
export interface TrackerLabelParts {
  name: string;
  handle: string;
  provider: string;
  primary?: boolean;
  access?: string;
  status?: string;
}

/** How a picker names a tracker: its name, handle and provider, then Primary and Read-only badges. */
export function trackerLabel(tracker: TrackerLabelParts): string {
  const badges = [
    tracker.primary ? 'primary' : null,
    tracker.access === 'read_only' ? 'read-only' : null,
    tracker.status && tracker.status !== 'active' ? tracker.status : null,
  ].filter(Boolean);
  return `${tracker.name} (${[tracker.handle, tracker.provider, ...badges].join(', ')})`;
}

/** The trackers a list can offer: not the detached ones, unless the list already holds one. */
export function attachableTrackers<T extends { id: number; status?: string }>(trackers: T[], selected: number[]): T[] {
  return trackers.filter((tracker) => tracker.status !== 'detached' || selected.includes(tracker.id));
}

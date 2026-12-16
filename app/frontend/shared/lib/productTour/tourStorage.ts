import type { TourVariant } from './tours';

export interface StoredTour {
  variant: TourVariant;
  stepId: string;
  projectId: number | null;
  runId: number | null;
  /** The card whose run the tour follows, by id and by its number on the board. */
  taskId?: number | null;
  taskNumber?: number | null;
  /**
   * The step a click on a `click` step leads to, taken once the page it opened arrives. Stored, because
   * some of those clicks are full page loads (the template page's Install link).
   */
  pendingStepId?: string | null;
  /** The page the member paused the tour on; resuming goes back there. Absent while the tour runs. */
  pausedAt?: string | null;
}

/** The first run the tour started, watched until it ends so the member hears about it. */
export interface WatchedRun {
  projectId: number;
  runId: number;
  taskId?: number | null;
  taskNumber?: number | null;
  since: number;
}

interface Stored {
  tour: StoredTour | null;
  watched: WatchedRun | null;
}

const STORAGE_KEY = 'product-tour';

// localStorage, so a paused tour survives signing out and back in. Keyed by member and company: the
// browser may be shared, and a tour belongs to one membership.
const keyFor = (owner: string | null) => (owner ? `${STORAGE_KEY}:${owner}` : STORAGE_KEY);

export function readStoredTour(owner: string | null): Stored {
  try {
    const raw = localStorage.getItem(keyFor(owner));
    const parsed = raw ? (JSON.parse(raw) as Partial<Stored>) : {};
    return { tour: parsed.tour ?? null, watched: parsed.watched ?? null };
  } catch {
    return { tour: null, watched: null };
  }
}

export function writeStoredTour(owner: string | null, stored: Stored): void {
  try {
    if (stored.tour || stored.watched) {
      localStorage.setItem(keyFor(owner), JSON.stringify(stored));
    } else {
      localStorage.removeItem(keyFor(owner));
    }
  } catch {
    // localStorage unavailable (private browsing, quota exceeded): the tour still runs in this page
  }
}

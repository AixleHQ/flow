const MODE_HINTS: Record<string, string> = {
  interactive: 'Each session waits for you in its terminal: you work alongside the agent.',
  non_interactive: 'Each session runs to the end on its own, without waiting for anyone.',
  automatic: 'Each session runs to the end on its own, without waiting for anyone.',
  mixed: 'Sessions whose step allows auto-run run on their own; the others wait for you.',
};

/** What a run mode means for whoever watches the run; null for a mode it does not know. */
export function modeHint(mode: string | null | undefined): string | null {
  return mode ? (MODE_HINTS[mode] ?? null) : null;
}

import type { ReactNode } from 'react';

import classes from './Illustrations.module.css';

const LOCK_PATH =
  'M5 13a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6z M11 16a1 1 0 1 0 2 0a1 1 0 0 0 -2 0 M8 11v-4a4 4 0 1 1 8 0v4';
const SPARK_PATH =
  'M16 18a2 2 0 0 1 2 2a2 2 0 0 1 2 -2a2 2 0 0 1 -2 -2a2 2 0 0 1 -2 2zm0 -12a2 2 0 0 1 2 2a2 2 0 0 1 2 -2a2 2 0 0 1 -2 -2a2 2 0 0 1 -2 2zm-7 12a6 6 0 0 1 6 -6a6 6 0 0 1 -6 -6a6 6 0 0 1 -6 6a6 6 0 0 1 6 6z';

const AGENTS = ['Claude Code', 'Codex', 'Cursor'];
const AGENT_ROWS = [22, 52, 82];

function Frame({ children }: { children: ReactNode }) {
  return (
    <svg viewBox="0 0 200 120" className={classes.svg} aria-hidden="true" focusable="false">
      {children}
    </svg>
  );
}

/** Three agents wired into Flow; the first one lit once an agent is connected. */
export function ConnectIllustration({ connected }: { connected: boolean }) {
  return (
    <Frame>
      {AGENTS.map((agent, index) => {
        const y = AGENT_ROWS[index];
        const lit = connected && index === 0;
        return (
          <g key={agent}>
            <rect className={classes.surface} x="12" y={y} width="82" height="20" rx="5" />
            <circle cx="23" cy={y + 10} r="3" className={lit ? classes.okFill : classes.barStrong} />
            <text className={classes.label} x="31" y={y + 13.5}>
              {agent}
            </text>
            <path
              className={lit ? classes.okLine : classes.dashed}
              d={`M94 ${y + 10} C 118 ${y + 10}, 118 60, 140 60`}
            />
          </g>
        );
      })}
      <rect className={classes.accentBox} x="140" y="40" width="48" height="40" rx="9" />
      <text className={classes.accentLabel} x="164" y="64" textAnchor="middle">
        Flow
      </text>
      {connected && (
        <>
          <circle cx="186" cy="42" r="7" className={classes.okFill} />
          <path className={classes.okTick} d="M182.8 42l2.2 2.2l4 -4" />
        </>
      )}
    </Frame>
  );
}

function BoardColumn({ x, cards, highlighted }: { x: number; cards: number; highlighted: number }) {
  return (
    <g>
      <rect className={classes.surface} x={x} y="22" width="54" height="86" rx="5" />
      <rect className={classes.barStrong} x={x + 7} y="29" width="22" height="4" rx="2" />
      {Array.from({ length: cards }, (_, index) => {
        const y = 40 + index * 21;
        const lit = highlighted === index;
        return (
          <g key={index}>
            <rect className={lit ? classes.accentBox : classes.surface} x={x + 5} y={y} width="44" height="17" rx="3" />
            <rect className={classes.bar} x={x + 10} y={y + 6} width={lit ? 24 : 28} height="4" rx="2" />
          </g>
        );
      })}
    </g>
  );
}

/**
 * A board with a tour tip over a card, or a lock while the tour cannot start. `runTip: false` drops the
 * tour's tip for a viewer, whose tour runs nothing.
 */
export function TourIllustration({ locked, runTip = true }: { locked: boolean; runTip?: boolean }) {
  return (
    <Frame>
      <BoardColumn x={12} cards={3} highlighted={-1} />
      <BoardColumn x={73} cards={2} highlighted={locked ? -1 : 0} />
      <BoardColumn x={134} cards={1} highlighted={-1} />
      {locked ? (
        <>
          <rect className={classes.surface} x="84" y="2" width="32" height="16" rx="8" />
          <g transform="translate(94 4) scale(.5)">
            <path className={classes.lock} d={LOCK_PATH} />
          </g>
        </>
      ) : (
        <>
          {runTip && (
            <>
              <rect className={classes.tip} x="74" y="2" width="78" height="18" rx="5" />
              <text className={classes.tipLabel} x="113" y="14" textAnchor="middle">
                Move it · 7 of 13
              </text>
              <path className={classes.tip} d="M96 19l4 5l4 -5z" />
            </>
          )}
          <path className={classes.cursor} d="M112 54l0 14l3.5 -3.2l2.6 5.6l2.2 -1l-2.6 -5.4l4.8 -.2z" />
        </>
      )}
    </Frame>
  );
}

/** A stack of template cards with Install on the top one. */
export function TemplatesIllustration() {
  return (
    <Frame>
      <g transform="rotate(-8 70 70)">
        <rect className={classes.surface} x="28" y="26" width="86" height="64" rx="6" />
        <rect className={classes.bar} x="38" y="36" width="40" height="5" rx="2.5" />
      </g>
      <g transform="rotate(7 140 70)">
        <rect className={classes.surface} x="92" y="24" width="86" height="64" rx="6" />
        <rect className={classes.bar} x="102" y="34" width="40" height="5" rx="2.5" />
      </g>
      <rect className={classes.surface} x="56" y="20" width="92" height="82" rx="7" />
      <rect className={classes.accentBox} x="66" y="30" width="16" height="16" rx="4" />
      <rect className={classes.barStrong} x="88" y="32" width="44" height="5" rx="2.5" />
      <rect className={classes.bar} x="88" y="41" width="30" height="4" rx="2" />
      <rect className={classes.bar} x="66" y="56" width="72" height="4" rx="2" />
      <rect className={classes.bar} x="66" y="64" width="56" height="4" rx="2" />
      <rect className={classes.accent} x="66" y="80" width="40" height="14" rx="4" />
      <text className={classes.onAccentLabel} x="86" y="90" textAnchor="middle">
        Install
      </text>
    </Frame>
  );
}

/** A prompt that AI turns into a workflow's steps. */
export function BuildIllustration() {
  return (
    <Frame>
      <rect className={classes.surface} x="12" y="14" width="176" height="30" rx="7" />
      <text className={classes.label} x="22" y="32.5">
        Triage bugs every morning
      </text>
      <rect className={classes.accent} x="160" y="20" width="22" height="18" rx="5" />
      <g transform="translate(164.5 22.5) scale(.55)">
        <path className={classes.spark} d={SPARK_PATH} />
      </g>
      <path className={classes.dashed} d="M100 44 L100 58" />
      <path className={classes.line} d="M48 70 L48 64 L152 64 L152 70 M100 64 L100 70" />
      <rect className={classes.surface} x="20" y="72" width="56" height="30" rx="5" />
      <rect className={classes.barStrong} x="28" y="80" width="26" height="4" rx="2" />
      <rect className={classes.bar} x="28" y="89" width="38" height="4" rx="2" />
      <rect className={classes.accentBox} x="78" y="72" width="44" height="30" rx="5" />
      <rect className={classes.accent} x="86" y="80" width="20" height="4" rx="2" />
      <rect className={classes.barStrong} x="86" y="89" width="28" height="4" rx="2" />
      <rect className={classes.surface} x="124" y="72" width="56" height="30" rx="5" />
      <rect className={classes.barStrong} x="132" y="80" width="26" height="4" rx="2" />
      <rect className={classes.bar} x="132" y="89" width="38" height="4" rx="2" />
    </Frame>
  );
}

import {
  autocompletion,
  type CompletionContext,
  type CompletionResult,
  completionStatus,
} from '@codemirror/autocomplete';
import { defaultKeymap, history, historyKeymap } from '@codemirror/commands';
import { type Extension, RangeSetBuilder, StateEffect, StateField } from '@codemirror/state';
import { Decoration, type DecorationSet, EditorView, keymap, WidgetType } from '@codemirror/view';

import {
  type MentionKind,
  mentionQueryAt,
  mentionToken,
  nameMatches,
  nameMatchRanges,
  scanMentions,
} from 'shared/lib/mentions';

export interface MentionCandidate {
  kind: MentionKind;
  id: number;
  name: string;
}

export interface MentionKeys {
  /** ⌘/Ctrl+Enter. */
  onSubmit?: () => void;
  /** Escape while no list is open. */
  onCancel?: () => void;
}

export const setMentionCandidates = StateEffect.define<readonly MentionCandidate[]>();

const candidatesField = StateField.define<readonly MentionCandidate[]>({
  create: () => [],
  update(value, tr) {
    for (const effect of tr.effects) if (effect.is(setMentionCandidates)) return effect.value;
    return value;
  },
});

class MentionWidget extends WidgetType {
  constructor(
    readonly kind: MentionKind,
    readonly label: string,
  ) {
    super();
  }

  eq(other: MentionWidget) {
    return other.kind === this.kind && other.label === this.label;
  }

  toDOM() {
    const pill = document.createElement('span');
    pill.className = 'cm-mention';
    pill.dataset.kind = this.kind;
    pill.textContent = `@${this.label}`;
    return pill;
  }
}

function buildPills(text: string): DecorationSet {
  const builder = new RangeSetBuilder<Decoration>();
  for (const mention of scanMentions(text)) {
    builder.add(
      mention.from,
      mention.to,
      Decoration.replace({ widget: new MentionWidget(mention.kind, mention.label) }),
    );
  }
  return builder.finish();
}

const pillsField = StateField.define<DecorationSet>({
  create: (state) => buildPills(state.doc.toString()),
  update: (pills, tr) => (tr.docChanged ? buildPills(tr.state.doc.toString()) : pills),
  provide: (field) => [
    EditorView.decorations.from(field),
    // The caret steps over a mention and Backspace removes it whole.
    EditorView.atomicRanges.of((view) => view.state.field(field)),
  ],
});

function mentionSource(context: CompletionContext): CompletionResult | null {
  const line = context.state.doc.lineAt(context.pos);
  const typed = mentionQueryAt(line.text, context.pos - line.from);
  if (!typed) return null;
  const matches = context.state.field(candidatesField).filter((candidate) => nameMatches(candidate.name, typed.query));
  if (matches.length === 0) return null;

  return {
    from: line.from + typed.from,
    filter: false,
    options: matches.map((candidate) => ({
      label: candidate.name,
      detail: candidate.kind === 'team' ? 'team' : undefined,
      type: candidate.kind,
      apply: (view, _completion, from, to) => {
        const insert = `${mentionToken(candidate.kind, candidate.id, candidate.name)} `;
        view.dispatch({
          changes: { from, to, insert },
          selection: { anchor: from + insert.length },
          userEvent: 'input.complete',
        });
      },
    })),
    getMatch: (completion) => nameMatchRanges(completion.label, typed.query),
  };
}

// CodeMirror widgets are plain DOM: Tabler's user / users icons from their path data (MIT).
const ICON_PATHS: Record<MentionKind, string[]> = {
  user: ['M8 7a4 4 0 1 0 8 0a4 4 0 0 0 -8 0', 'M6 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2'],
  team: [
    'M5 7a4 4 0 1 0 8 0a4 4 0 1 0 -8 0',
    'M3 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2',
    'M16 3.13a4 4 0 0 1 0 7.75',
    'M21 21v-2a4 4 0 0 0 -3 -3.85',
  ],
};

function kindIcon(kind: MentionKind): Element {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  for (const [name, value] of Object.entries({
    width: '14',
    height: '14',
    viewBox: '0 0 24 24',
    fill: 'none',
    stroke: 'currentColor',
    'stroke-width': '2',
    'stroke-linecap': 'round',
    'stroke-linejoin': 'round',
    'aria-hidden': 'true',
  })) {
    svg.setAttribute(name, value);
  }
  for (const d of ICON_PATHS[kind]) {
    const path = document.createElementNS(ns, 'path');
    path.setAttribute('d', d);
    svg.appendChild(path);
  }
  return svg;
}

const theme = EditorView.theme({
  '&': {
    background: 'var(--app-bg-paper)',
    border: '1px solid var(--app-border-default)',
    borderRadius: '5px',
    color: 'var(--mantine-color-text)',
    fontSize: '13px',
    transition: 'border-color .12s',
  },
  '&.cm-focused': { outline: 'none', borderColor: 'var(--app-accent-muted)' },
  '.cm-scroller': {
    fontFamily: 'inherit',
    lineHeight: '1.6',
    maxHeight: 'var(--mention-editor-max-height, none)',
    overflow: 'auto',
  },
  '.cm-content': {
    padding: '8px 11px',
    minHeight: 'var(--mention-editor-min-height, 60px)',
    caretColor: 'var(--mantine-color-text)',
  },
  '.cm-line': { padding: 0 },
  '.cm-placeholder': { color: 'var(--mantine-color-placeholder)' },
  '.cm-mention': {
    padding: '0 5px',
    borderRadius: '4px',
    background: 'var(--mantine-color-brand-light)',
    color: 'var(--app-primary-strong)',
    fontWeight: '600',
    whiteSpace: 'nowrap',
  },
  '.cm-tooltip': {
    background: 'var(--app-bg-elevated)',
    border: '1px solid var(--app-border-default)',
    borderRadius: '6px',
    color: 'var(--mantine-color-text)',
    boxShadow: 'var(--mantine-shadow-md)',
    overflow: 'hidden',
  },
  '.cm-tooltip.cm-tooltip-autocomplete > ul': {
    maxHeight: '260px',
    minWidth: '220px',
    padding: '4px',
    fontFamily: 'inherit',
  },
  '.cm-tooltip.cm-tooltip-autocomplete > ul > li': {
    display: 'flex',
    alignItems: 'center',
    gap: '8px',
    padding: '6px 8px',
    borderRadius: '4px',
    fontSize: '13px',
  },
  '.cm-tooltip.cm-tooltip-autocomplete > ul > li[aria-selected]': {
    background: 'var(--mantine-color-brand-light)',
    color: 'var(--mantine-color-text)',
  },
  '.cm-completionMatchedText': { textDecoration: 'none', fontWeight: '600', color: 'var(--app-primary-strong)' },
  '.cm-completionDetail': {
    marginLeft: 'auto',
    fontStyle: 'normal',
    fontSize: '11px',
    color: 'var(--mantine-color-dimmed)',
  },
  '.cm-mention-option-icon': { display: 'inline-flex', color: 'var(--mantine-color-dimmed)' },
});

/** `keys` is read on every key press, so its handlers may change while the editor lives. */
export function mentionExtensions(keys: { current: MentionKeys }): Extension[] {
  return [
    candidatesField,
    pillsField,
    history(),
    autocompletion({
      override: [mentionSource],
      activateOnTyping: true,
      icons: false,
      addToOptions: [
        {
          position: 20,
          render: (completion) => {
            const icon = document.createElement('span');
            icon.className = 'cm-mention-option-icon';
            icon.appendChild(kindIcon(completion.type === 'team' ? 'team' : 'user'));
            return icon;
          },
        },
      ],
    }),
    keymap.of([
      {
        key: 'Mod-Enter',
        run: () => {
          keys.current.onSubmit?.();
          return Boolean(keys.current.onSubmit);
        },
      },
      {
        key: 'Escape',
        run: () => {
          keys.current.onCancel?.();
          return Boolean(keys.current.onCancel);
        },
      },
      ...defaultKeymap,
      ...historyKeymap,
    ]),
    // Escape belongs to the field while its list is open, or when the field cancels on it, and not
    // to the drawer around it: Mantine's window listener skips a key press whose target carries this.
    EditorView.contentAttributes.of((view) =>
      completionStatus(view.state) === 'active' || keys.current.onCancel
        ? { 'data-mantine-stop-propagation': 'true' }
        : null,
    ),
    EditorView.lineWrapping,
    theme,
  ];
}

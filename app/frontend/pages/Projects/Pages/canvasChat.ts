const MAX_TEXT = 4000;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

const str = (value: unknown) => (typeof value === 'string' ? value.trim() : '');

/**
 * The chat message a canvas control posted (`flow.send`, `flow.choose`, `flow.set` from the canvas
 * toolkit), or null for anything else, comments included. The frame runs the page's own code, so
 * the caller checks the message's source and origin and this reads only the expected fields.
 */
export function chatTextFromCanvas(data: unknown): string | null {
  if (!isRecord(data) || data.type !== 'flow:canvas') return null;

  let text = '';
  switch (data.kind) {
    case 'send':
      text = str(data.text);
      break;
    case 'choose':
      text = str(data.option) && `Chose: ${str(data.option)}`;
      break;
    case 'set': {
      const name = str(data.name);
      const value = ['string', 'number', 'boolean'].includes(typeof data.value) ? String(data.value) : '';
      text = name && `Set ${name} = ${value}`;
      break;
    }
    default:
      return null;
  }
  return text ? text.slice(0, MAX_TEXT) : null;
}

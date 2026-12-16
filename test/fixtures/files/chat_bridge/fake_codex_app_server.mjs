// A Codex app-server for Sessions::Chat::Bridge's tests, writing every message it gets to
// FAKE_CODEX_LOG. Each turn starts one command, which runs on as a background terminal until it
// is terminated: "Serve" ends its turn with the command still running, as a dev server does;
// any other prompt leaves the turn open until turn/interrupt.
import fs from 'node:fs';
import readline from 'node:readline';

const log = process.env.FAKE_CODEX_LOG;
const send = (message) => process.stdout.write(`${JSON.stringify(message)}\n`);
const notify = (method, params) => send({ method, params });
const terminals = new Map();
let turns = 0;
let open = null;

readline.createInterface({ input: process.stdin }).on('line', (line) => {
  const message = JSON.parse(line);
  if (log) fs.appendFileSync(log, `${line}\n`);
  const { id, method, params } = message;
  if (!method || id === undefined) return;
  switch (method) {
    case 'initialize':
      send({ id, result: { userAgent: 'fake_codex/9.9.9 (test)' } });
      break;
    case 'thread/start':
      send({ id, result: { thread: { id: 'thread-1' }, model: 'fake-model' } });
      break;
    case 'turn/start': {
      turns += 1;
      const turnId = `turn-${turns}`;
      const text = params.input[0].text;
      const item = { id: `exec-${turns}`, type: 'commandExecution', command: text === 'Serve' ? 'npm run dev' : 'sleep 90', cwd: '/' };
      send({ id, result: { turn: { id: turnId } } });
      notify('turn/started', { turn: { id: turnId } });
      notify('item/started', { item });
      terminals.set(`process-${turns}`, item);
      if (text === 'Serve') {
        notify('item/completed', { item: { ...item, status: 'completed', aggregatedOutput: 'listening' } });
        notify('turn/completed', { turn: { id: turnId, status: 'completed' } });
      } else {
        open = turnId;
      }
      break;
    }
    case 'turn/interrupt':
      send({ id, result: {} });
      if (open) notify('turn/completed', { turn: { id: open, status: 'interrupted' } });
      open = null;
      break;
    case 'thread/backgroundTerminals/list':
      send({
        id,
        result: {
          data: [...terminals].map(([processId, item]) => ({ processId, itemId: item.id, command: item.command })),
          nextCursor: null,
        },
      });
      break;
    case 'thread/backgroundTerminals/terminate':
      send({ id, result: { terminated: terminals.delete(params.processId) } });
      break;
    default:
      send({ id, error: { code: -32601, message: `unknown method ${method}` } });
  }
});

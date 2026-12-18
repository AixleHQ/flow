// Claude Code in `-p --input-format stream-json` mode for Sessions::Chat::Bridge's tests. It
// answers `initialize` with its commands, described, and names them again, bare, in the `init`
// that comes with the first message, as the real one does.
import readline from 'node:readline';

const send = (message) => process.stdout.write(`${JSON.stringify(message)}\n`);
const COMMANDS = [
  { name: 'compact', description: 'Clear the history but keep a summary', argumentHint: '<instructions>' },
  { name: 'review', description: 'Review a pull request', argumentHint: '' },
  { name: '__remote-workflow', description: 'internal', argumentHint: '' },
];
let started = false;

readline.createInterface({ input: process.stdin }).on('line', (line) => {
  const message = JSON.parse(line);
  if (message.type === 'control_request' && message.request?.subtype === 'initialize') {
    send({
      type: 'control_response',
      response: { subtype: 'success', request_id: message.request_id, response: { commands: COMMANDS } },
    });
    return;
  }
  if (message.type !== 'user') return;
  if (!started) {
    started = true;
    send({
      type: 'system',
      subtype: 'init',
      session_id: 'claude-1',
      model: 'fake',
      slash_commands: COMMANDS.map((c) => c.name),
    });
  }
  send({ type: 'assistant', message: { id: 'm1', content: [{ type: 'text', text: 'Done.' }] } });
  send({ type: 'result', subtype: 'success', session_id: 'claude-1', usage: {}, result: 'Done.' });
});

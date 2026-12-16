// An ACP agent for Sessions::Chat::Bridge's tests: it answers the calls the bridge makes,
// asks for one permission in every turn, and writes every message it gets to FAKE_ACP_LOG.
// A loaded session's history is replayed after the answer to session/load, as Gemini CLI does.
// FAKE_ACP_REFUSE_FIRST refuses the first session/new; the prompt "Quota" ends on a quota
// error, "Quit" exits, and "Hang" starts a call that never ends until session/cancel, after
// which no update closes it (Grok's way).
import fs from 'node:fs';
import readline from 'node:readline';

const log = process.env.FAKE_ACP_LOG;
const send = (message) => process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', ...message })}\n`);
const update = (sessionId, fields) => send({ method: 'session/update', params: { sessionId, update: fields } });
const waiting = new Map();
let asked = 100;
let hanging = null;
let refused = !process.env.FAKE_ACP_REFUSE_FIRST;

const options = [{
  id: 'model', name: 'Model', category: 'model', type: 'select', currentValue: 'slow',
  options: [{ value: 'slow', name: 'Slow' }, { value: 'fast', name: 'Fast' }],
}];

readline.createInterface({ input: process.stdin }).on('line', async (line) => {
  const message = JSON.parse(line);
  if (log) fs.appendFileSync(log, `${line}\n`);
  if (!message.method) {
    waiting.get(message.id)?.(message.result);
    return;
  }
  const { id, method, params } = message;
  if (method === 'session/cancel') {
    hanging?.();
  } else if (method === 'initialize') {
    send({ id, result: { protocolVersion: 1, agentInfo: { name: 'fake-agent', version: '9.9.9' }, agentCapabilities: { loadSession: true } } });
  } else if (method === 'session/new') {
    if (!refused) {
      refused = true;
      send({ id, error: { code: -32000, message: 'Authentication required' } });
      return;
    }
    send({ id, result: { sessionId: 'fake-session-1', configOptions: options } });
  } else if (method === 'session/load') {
    send({ id, result: { configOptions: options } });
    setTimeout(() => {
      update(params.sessionId, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'Earlier message' } });
      update(params.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Earlier answer.' } });
    }, 100);
  } else if (method === 'session/set_config_option') {
    send({ id, result: { configOptions: options.map((o) => ({ ...o, currentValue: params.value })) } });
  } else if (method === 'session/prompt') {
    const text = params.prompt.map((part) => part.text).join('');
    const sid = params.sessionId;
    if (text === 'Quit') {
      process.stderr.write('Error: the model is gone\n');
      process.exit(3);
    }
    if (text === 'Hang') {
      update(sid, { sessionUpdate: 'tool_call', toolCallId: `call-${id}`, title: 'Run `sleep 90`', kind: 'execute', status: 'in_progress', rawInput: { command: 'sleep 90' } });
      await new Promise((resolve) => { hanging = resolve; });
      send({ id, result: { stopReason: 'cancelled' } });
      return;
    }
    if (text === 'Quota') {
      send({ id, error: { code: 429, message: 'You have exhausted your daily quota on this model.' } });
      return;
    }
    update(sid, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 'Thinking it over.' } });
    update(sid, { sessionUpdate: 'tool_call', toolCallId: `call-${id}`, title: 'Run `ls`', kind: 'execute', status: 'pending', rawInput: { command: 'ls' } });
    asked += 1;
    const permission = new Promise((resolve) => waiting.set(asked, resolve));
    send({
      id: asked, method: 'session/request_permission',
      params: { sessionId: sid, toolCall: { toolCallId: `call-${id}` }, options: [
        { optionId: 'no', name: 'Reject', kind: 'reject_once' },
        { optionId: 'yes-always', name: 'Always', kind: 'allow_always' },
      ] },
    });
    await permission;
    update(sid, { sessionUpdate: 'tool_call_update', toolCallId: `call-${id}`, status: 'completed', rawOutput: { stdout: 'README.md' } });
    update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'You said: ' } });
    update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text } });
    send({ id, result: { stopReason: 'end_turn' } });
  } else if (id !== undefined) {
    send({ id, error: { code: -32601, message: `no ${method}` } });
  }
});

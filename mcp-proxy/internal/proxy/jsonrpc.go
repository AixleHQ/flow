package proxy

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
)

// limit is a session's tool limit on a server: the tool names it allows. Nil allows every
// tool.
type limit map[string]bool

func newLimit(a Authorization) limit {
	if !a.Limited {
		return nil
	}
	l := limit{}
	for _, name := range a.AllowedTools {
		l[name] = true
	}
	return l
}

// call is the one JSON-RPC message a limited server is sent, read with exact key matches.
type call struct {
	id     json.RawMessage
	method string
	tool   string
	// answer says the message has no method and carries a result or an error: the
	// client's answer to a request the server sent it.
	answer bool
	// body is the message as the proxy forwards it: re-encoded from what it read, so the
	// server parses exactly the keys the proxy checked.
	body []byte
}

var (
	errBatch     = errors.New("batch")
	errNotObject = errors.New("not a JSON-RPC message")
	errAmbiguous = errors.New("ambiguous keys")
)

// The keys a server may read case-insensitively: encoding/json does, and so does any
// server that decodes into Go structs. A message where one of them is spelled another
// way would be read one way here and another way there, so it is refused.
var (
	messageKeys = []string{"jsonrpc", "id", "method", "params", "result", "error"}
	paramKeys   = []string{"name", "arguments", "_meta", "task"}
)

// clientMethods are the requests a client sends a server in the protocol versions
// 2025-06-18 to 2026-07-28. A limited server is sent no other request: the limit is
// checked on `tools/call` alone, so a method the proxy does not know is one it cannot
// judge, and a server that reads a method name differently from the proxy would
// otherwise get a call the proxy never saw. A method a later protocol adds is refused
// until it is listed here.
var clientMethods = map[string]bool{
	"initialize": true, "ping": true, "server/discover": true, "logging/setLevel": true,
	"tools/list": true, "tools/call": true,
	"resources/list": true, "resources/templates/list": true, "resources/read": true,
	"resources/subscribe": true, "resources/unsubscribe": true, "subscriptions/listen": true,
	"prompts/list": true, "prompts/get": true, "completion/complete": true,
	"tasks/get": true, "tasks/result": true, "tasks/list": true, "tasks/cancel": true, "tasks/update": true,
}

// known says whether a limited server may be sent the message: a request the protocol
// defines, a notification, or an answer to the server's own request.
func (c call) known() bool {
	switch {
	case c.method == "":
		return c.answer
	case strings.HasPrefix(c.method, "notifications/"):
		return true
	default:
		return clientMethods[c.method]
	}
}

// readCall reads the body of a POST to a limited server. It refuses a batch (MCP dropped
// batching in protocol 2025-06-18, and an answer to a batched tools/list would pass
// unfiltered), anything that is not one JSON object, and a key that only differs in case
// from a key the proxy reads.
func readCall(body []byte) (call, error) {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) > 0 && trimmed[0] == '[' {
		return call{}, errBatch
	}
	var msg map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &msg); err != nil || msg == nil {
		return call{}, errNotObject
	}
	if ambiguous(msg, messageKeys) {
		return call{}, errAmbiguous
	}
	c := call{id: msg["id"]}
	if raw, ok := msg["method"]; ok {
		if err := json.Unmarshal(raw, &c.method); err != nil {
			return call{}, errNotObject
		}
	} else {
		_, result := msg["result"]
		_, failure := msg["error"]
		c.answer = result || failure
	}
	if c.method == "tools/call" {
		var params map[string]json.RawMessage
		if err := json.Unmarshal(msg["params"], &params); err != nil || params == nil {
			return call{}, errNotObject
		}
		if ambiguous(params, paramKeys) {
			return call{}, errAmbiguous
		}
		if err := json.Unmarshal(params["name"], &c.tool); err != nil {
			return call{}, errNotObject
		}
		encoded, err := encode(params)
		if err != nil {
			return call{}, err
		}
		msg["params"] = encoded
	}
	encoded, err := encode(msg)
	if err != nil {
		return call{}, err
	}
	c.body = encoded
	return c, nil
}

// ambiguous says whether two keys of an object are the same under case folding, or a key
// matches one of want under case folding without being it.
func ambiguous(obj map[string]json.RawMessage, want []string) bool {
	seen := make([]string, 0, len(obj))
	for key := range obj {
		for _, other := range seen {
			if strings.EqualFold(key, other) {
				return true
			}
		}
		seen = append(seen, key)
		for _, w := range want {
			if key != w && strings.EqualFold(key, w) {
				return true
			}
		}
	}
	return false
}

// filterJSON drops the tools the limit does not name from every JSON-RPC message in
// data that answers with a tool list: one message or an array of them. It reports
// whether it changed anything. A message whose `result.tools` cannot be read as a list
// loses it entirely: what the proxy cannot read, it does not pass.
func (l limit) filterJSON(data []byte) ([]byte, bool) {
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 {
		return data, false
	}
	if trimmed[0] == '[' {
		var items []json.RawMessage
		if json.Unmarshal(trimmed, &items) != nil {
			return data, false
		}
		changed := false
		for i, item := range items {
			if out, ok := l.filterMessage(item); ok {
				items[i] = out
				changed = true
			}
		}
		if !changed {
			return data, false
		}
		out, err := encode(items)
		if err != nil {
			return data, false
		}
		return out, true
	}
	return l.filterMessage(trimmed)
}

func (l limit) filterMessage(raw []byte) ([]byte, bool) {
	var msg map[string]json.RawMessage
	if json.Unmarshal(raw, &msg) != nil {
		return raw, false
	}
	resultRaw, ok := msg["result"]
	if !ok {
		return raw, false
	}
	var result map[string]json.RawMessage
	if json.Unmarshal(resultRaw, &result) != nil {
		return raw, false
	}
	toolsRaw, ok := result["tools"]
	if !ok {
		return raw, false
	}
	var tools []json.RawMessage
	kept := []json.RawMessage{}
	if json.Unmarshal(toolsRaw, &tools) == nil {
		for _, tool := range tools {
			var named map[string]json.RawMessage
			var name string
			if json.Unmarshal(tool, &named) == nil && json.Unmarshal(named["name"], &name) == nil && l[name] {
				kept = append(kept, tool)
			}
		}
	}
	var err error
	if result["tools"], err = encode(kept); err != nil {
		return raw, false
	}
	if msg["result"], err = encode(result); err != nil {
		return raw, false
	}
	out, err := encode(msg)
	if err != nil {
		return raw, false
	}
	return out, true
}

// encode is json.Marshal without HTML escaping and without the trailing newline.
func encode(v any) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimRight(buf.Bytes(), "\n"), nil
}

// rpcID is a request's id for an answer: its own, or null.
func rpcID(id json.RawMessage) json.RawMessage {
	if len(id) == 0 {
		return json.RawMessage("null")
	}
	return id
}

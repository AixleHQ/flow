package proxy

import (
	"bufio"
	"errors"
	"io"
	"net/url"
	"strings"
)

// errForeignEndpoint ends a legacy SSE stream whose `endpoint` event names another
// origin: the agent would send its session key there.
var errForeignEndpoint = errors.New("the server named a message endpoint on another origin")

// eventRewriter changes one server-sent event, given as its lines without the blank line
// that ends it. It returns the lines to send, or an error that ends the stream.
type eventRewriter func(lines []string) ([]string, error)

// copyEvents reads a text/event-stream from src one event at a time, passes each through
// rewrite and writes it to dst, flushing after each event so the agent gets it at once.
// touch is called on every read and write, for the idle timer.
func copyEvents(dst io.Writer, flush func() error, src io.Reader, rewrite eventRewriter, touch func()) error {
	reader := bufio.NewReaderSize(src, 64*1024)
	var lines []string
	emit := func() error {
		out, err := rewrite(lines)
		lines = lines[:0]
		if err != nil {
			return err
		}
		if _, err := io.WriteString(dst, strings.Join(out, "\n")+"\n\n"); err != nil {
			return err
		}
		touch()
		return flush()
	}
	for {
		line, err := reader.ReadString('\n')
		if len(line) > 0 {
			touch()
		}
		if err != nil && err != io.EOF {
			return err
		}
		trimmed := strings.TrimRight(line, "\r\n")
		if line != "" && trimmed == "" && strings.HasSuffix(line, "\n") {
			if len(lines) > 0 {
				if werr := emit(); werr != nil {
					return werr
				}
			}
		} else if line != "" {
			lines = append(lines, trimmed)
		}
		if err == io.EOF {
			if len(lines) > 0 {
				return emit()
			}
			return nil
		}
	}
}

// eventData is an event's type and its data, the data lines joined as the SSE format
// joins them.
func eventData(lines []string) (event string, data string, first int) {
	first = -1
	var parts []string
	for i, line := range lines {
		switch {
		case line == "event" || strings.HasPrefix(line, "event:"):
			event = strings.TrimPrefix(strings.TrimPrefix(line, "event"), ":")
			event = strings.TrimPrefix(event, " ")
		case line == "data" || strings.HasPrefix(line, "data:"):
			if first < 0 {
				first = i
			}
			v := strings.TrimPrefix(strings.TrimPrefix(line, "data"), ":")
			parts = append(parts, strings.TrimPrefix(v, " "))
		}
	}
	return event, strings.Join(parts, "\n"), first
}

// withData is lines with every data line replaced by one carrying data, at the first data
// line's place.
func withData(lines []string, first int, data string) []string {
	out := make([]string, 0, len(lines))
	for i, line := range lines {
		isData := line == "data" || strings.HasPrefix(line, "data:")
		if i == first {
			out = append(out, "data: "+data)
		} else if !isData {
			out = append(out, line)
		}
	}
	return out
}

// streamRewriter is the rewrite of one answer's events: the tool filter on a limited
// server, and on the legacy transport the `endpoint` event's address.
func streamRewriter(l limit, legacy bool, upstream *url.URL, serverID string) eventRewriter {
	return func(lines []string) ([]string, error) {
		event, data, first := eventData(lines)
		if first < 0 {
			return lines, nil
		}
		if legacy && event == "endpoint" {
			rewritten, ok := endpointFor(upstream, serverID, data)
			if !ok {
				return nil, errForeignEndpoint
			}
			return withData(lines, first, rewritten), nil
		}
		if l != nil {
			if filtered, ok := l.filterJSON([]byte(data)); ok {
				return withData(lines, first, string(filtered)), nil
			}
		}
		return lines, nil
	}
}

// MessagesPath is the path below a server, on the legacy transport, that the agent posts
// its messages to; the query's `p` carries the server's own path and query.
const MessagesPath = "messages"

// endpointFor turns the server's message address into the proxy's. The answer is a
// relative reference (`<id>/messages?p=…`), which the agent resolves against the address
// it opened the stream on (`…/<id>`), so it is right whether the agent reaches the proxy
// directly or through a runner's local proxy, whose path differs.
func endpointFor(upstream *url.URL, serverID, data string) (string, bool) {
	ref, err := url.Parse(strings.TrimSpace(data))
	if err != nil {
		return "", false
	}
	target := upstream.ResolveReference(ref)
	if target.Scheme != upstream.Scheme || target.Host != upstream.Host {
		return "", false
	}
	return serverID + "/" + MessagesPath + "?p=" + url.QueryEscape(target.RequestURI()), true
}

// messagesTarget is the server's address for a post to MessagesPath: the `p` reference
// resolved against the server's own address, and refused unless it stays on its origin.
func messagesTarget(upstream *url.URL, p string) (*url.URL, bool) {
	if !strings.HasPrefix(p, "/") || strings.HasPrefix(p, "//") || strings.HasPrefix(p, "/\\") {
		return nil, false
	}
	ref, err := url.Parse(p)
	if err != nil || ref.Scheme != "" || ref.Host != "" || ref.User != nil {
		return nil, false
	}
	target := upstream.ResolveReference(ref)
	if target.Scheme != upstream.Scheme || target.Host != upstream.Host {
		return nil, false
	}
	return target, true
}

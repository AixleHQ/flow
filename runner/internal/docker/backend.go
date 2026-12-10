package docker

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"strconv"
	"strings"
	"time"

	"github.com/aixlehq/aixle-runner/internal/protocol"
)

// SessionBackend is where the session ops run: the session container of a
// container-mode machine (Environment), or the machine itself as the agent user
// of a host-mode one (host.Backend; runner-host-mode.md §5.2). Its methods take
// payloads that SessionOps has decoded and validated, so the two backends share
// the payload rules, `batch`, the output caps and the `session_required` rule.
//
// A backend answers `no_session_container` when the session has no running (or,
// for the file ops, existing) place to act in, and `session_mismatch` when that
// place belongs to another session than the op's envelope names.
type SessionBackend interface {
	RunExec(ctx context.Context, sessionID int64, p ExecPayload) protocol.Result
	RunWriteFile(ctx context.Context, sessionID int64, p WriteFilePayload, content []byte) protocol.Result
	RunReadFile(ctx context.Context, sessionID int64, p ReadFilePayload) protocol.Result
	RunStatus(ctx context.Context, sessionID int64) protocol.Result
	// RunLogs returns the tail of the terminal output, at most limit bytes
	// (1 to OutputCap).
	RunLogs(ctx context.Context, sessionID int64, limit int64) protocol.Result
}

var (
	_ SessionBackend = (*Environment)(nil)
)

// RunExec is `exec` on a validated payload.
func (e *Environment) RunExec(ctx context.Context, sessionID int64, p ExecPayload) protocol.Result {
	return e.exec(ctx, sessionID, p)
}

// RunWriteFile is `write_file` on a validated payload with its decoded content.
func (e *Environment) RunWriteFile(ctx context.Context, sessionID int64, p WriteFilePayload, content []byte) protocol.Result {
	return e.writeFile(ctx, sessionID, p, content)
}

// RunReadFile is `read_file` on a validated payload.
func (e *Environment) RunReadFile(ctx context.Context, sessionID int64, p ReadFilePayload) protocol.Result {
	return e.readFile(ctx, sessionID, p)
}

// SessionOps are the handlers of the session ops of protocol 1 that both backends
// have: `exec`, `write_file`, `read_file`, `batch`, `status` and `logs`. Each
// needs the envelope's `session_id`.
func SessionOps(b SessionBackend) map[string]Handler {
	return map[string]Handler{
		"exec": SessionOp(func(ctx context.Context, id int64, raw json.RawMessage) protocol.Result {
			var p ExecPayload
			if r := decodePayload(raw, &p, "an exec payload"); r != nil {
				return *r
			}
			if r := p.validate(); r != nil {
				return *r
			}
			return b.RunExec(ctx, id, p)
		}),
		"write_file": SessionOp(func(ctx context.Context, id int64, raw json.RawMessage) protocol.Result {
			var p WriteFilePayload
			if r := decodePayload(raw, &p, "a write_file payload"); r != nil {
				return *r
			}
			content, r := p.validate()
			if r != nil {
				return *r
			}
			return b.RunWriteFile(ctx, id, p, content)
		}),
		"read_file": SessionOp(func(ctx context.Context, id int64, raw json.RawMessage) protocol.Result {
			var p ReadFilePayload
			if r := decodePayload(raw, &p, "{path}"); r != nil {
				return *r
			}
			if r := p.validate(); r != nil {
				return *r
			}
			return b.RunReadFile(ctx, id, p)
		}),
		"batch": SessionOp(func(ctx context.Context, id int64, raw json.RawMessage) protocol.Result {
			return Batch(ctx, b, id, raw)
		}),
		"status": SessionOp(func(ctx context.Context, id int64, _ json.RawMessage) protocol.Result {
			return b.RunStatus(ctx, id)
		}),
		"logs": SessionOp(func(ctx context.Context, id int64, raw json.RawMessage) protocol.Result {
			limit, r := ParseLogs(raw)
			if r != nil {
				return *r
			}
			return b.RunLogs(ctx, id, limit)
		}),
	}
}

// SessionOp reads the envelope's `session_id` once and passes it on. A session op
// whose envelope names no session, or not a positive id, is refused before its
// payload is read.
func SessionOp(h SessionHandler) Handler { return sessionOp(h) }

// EnvironmentOp runs an environment op. It takes no session, and the platform
// sends it none (PROTOCOL.md §5.4).
func EnvironmentOp(h EnvironmentHandler) Handler { return environmentOp(h) }

// BatchPayload is the payload of `batch`.
type BatchPayload struct {
	Ops []BatchStep `json:"ops"`
}

// BatchStep is one op of a batch.
type BatchStep struct {
	Op      string          `json:"op"`
	Payload json.RawMessage `json:"payload"`
}

// The ops a batch may hold.
var batchOps = []string{"exec", "write_file", "read_file"}

// Batch is `batch`: it runs its ops in order until the first that fails, which is
// one with an `error` result or an exec with a non-zero exit code. Every step is
// checked before the first runs, so an invalid batch runs nothing.
func Batch(ctx context.Context, b SessionBackend, sessionID int64, raw json.RawMessage) protocol.Result {
	var p BatchPayload
	if r := decodePayload(raw, &p, "{ops}"); r != nil {
		return *r
	}
	if len(p.Ops) == 0 {
		return *invalid("`ops` must be a non-empty array")
	}
	steps := make([]func(context.Context) protocol.Result, len(p.Ops))
	for i, step := range p.Ops {
		run, r := batchStep(b, sessionID, step)
		if r != nil {
			r.Error.Message = fmt.Sprintf("ops[%d]: %s", i, r.Error.Message)
			return *r
		}
		steps[i] = run
	}

	results := make([]protocol.Result, 0, len(steps))
	for i, run := range steps {
		r := run(ctx)
		results = append(results, r)
		if ctx.Err() != nil {
			return protocol.ErrorResult(ClassBatchStepFailed, "the runner stopped during the batch: "+ctx.Err().Error())
		}
		if failed, why := stepFailed(r); failed {
			return protocol.Result{
				Status: protocol.StatusError,
				Data:   map[string]any{"results": results},
				Error: &protocol.ResultError{Class: ClassBatchStepFailed,
					Message: fmt.Sprintf("ops[%d] (%s) failed: %s; the %d ops after it did not run", i, p.Ops[i].Op, why, len(steps)-i-1)},
			}
		}
	}
	return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{"results": results}}
}

func stepFailed(r protocol.Result) (bool, string) {
	if r.Status != protocol.StatusOK {
		if r.Error != nil {
			return true, r.Error.Class + ": " + r.Error.Message
		}
		return true, r.Status
	}
	if r.ExitCode != nil && *r.ExitCode != 0 {
		return true, fmt.Sprintf("exit code %d", *r.ExitCode)
	}
	return false, ""
}

func batchStep(b SessionBackend, sessionID int64, step BatchStep) (func(context.Context) protocol.Result, *protocol.Result) {
	raw := step.Payload
	if len(raw) == 0 || string(raw) == "null" {
		raw = json.RawMessage(`{}`)
	}
	switch step.Op {
	case "exec":
		var p ExecPayload
		if r := decodePayload(raw, &p, "an exec payload"); r != nil {
			return nil, r
		}
		if r := p.validate(); r != nil {
			return nil, r
		}
		return func(ctx context.Context) protocol.Result { return b.RunExec(ctx, sessionID, p) }, nil
	case "write_file":
		var p WriteFilePayload
		if r := decodePayload(raw, &p, "a write_file payload"); r != nil {
			return nil, r
		}
		content, r := p.validate()
		if r != nil {
			return nil, r
		}
		return func(ctx context.Context) protocol.Result { return b.RunWriteFile(ctx, sessionID, p, content) }, nil
	case "read_file":
		var p ReadFilePayload
		if r := decodePayload(raw, &p, "{path}"); r != nil {
			return nil, r
		}
		if r := p.validate(); r != nil {
			return nil, r
		}
		return func(ctx context.Context) protocol.Result { return b.RunReadFile(ctx, sessionID, p) }, nil
	}
	return nil, invalid("`op` must be one of %s, got %q", strings.Join(batchOps, ", "), step.Op)
}

// Batch is `batch` against the session container.
func (e *Environment) Batch(ctx context.Context, sessionID int64, raw json.RawMessage) protocol.Result {
	return Batch(ctx, e, sessionID, raw)
}

// ExecTimeout is the timeout, in seconds, an exec runs under: the payload's, cut
// to the time left until the op's `deadline_at`, which bounds every exec because
// after it nobody waits for the result and the serial ops loop must move on. A
// command without a timeout gets the time left. byDeadline says the deadline set
// it. Zero is no timeout.
func ExecTimeout(ctx context.Context, p ExecPayload) (timeout int64, byDeadline bool) {
	timeout = p.Timeout
	if deadline, ok := protocol.OpDeadline(ctx); ok {
		left := max(int64(math.Ceil(time.Until(deadline).Seconds())), 1)
		if timeout == 0 || timeout > left {
			timeout, byDeadline = left, true
		}
	}
	return timeout, byDeadline
}

// TimeoutCommand wraps cmd in coreutils `timeout`, which ends the command's
// process group: SIGTERM after timeout seconds, SIGKILL five seconds later. The
// daemon cannot end an exec, and the host has no one else to do it. Zero returns
// cmd as it is.
func TimeoutCommand(cmd []string, timeout int64) []string {
	if timeout <= 0 {
		return cmd
	}
	return append([]string{"timeout", "-k", strconv.Itoa(timeoutKillAfter), strconv.FormatInt(timeout, 10)}, cmd...)
}

// ExecGuard is the context a command's output is read under: the timeout, the
// kill that follows it and a grace period, after which the runner stops reading.
func ExecGuard(ctx context.Context, timeout int64) (context.Context, context.CancelFunc) {
	if timeout <= 0 {
		return ctx, func() {}
	}
	return context.WithTimeout(ctx, time.Duration(timeout)*time.Second+time.Duration(timeoutKillAfter)*time.Second+timeoutGrace)
}

// TimeoutError is the `exec_timeout` error of an exec that did not finish within
// its timeout, or nil. guardFired says the guard ran out before the command ended;
// otherwise `timeout` ended it, which its exit code 124 or 137 after the whole
// timeout shows.
func TimeoutError(p ExecPayload, timeout int64, byDeadline, guardFired, hasCode bool, code int, elapsed time.Duration) *protocol.ResultError {
	timedOut := guardFired ||
		(timeout > 0 && hasCode && (code == timeoutExitTerm || code == timeoutExitKill) &&
			elapsed >= time.Duration(timeout)*time.Second)
	if !timedOut {
		return nil
	}
	message := fmt.Sprintf("the command did not finish within its timeout of %d s and was ended", timeout)
	switch {
	case byDeadline && p.Timeout == 0:
		message = fmt.Sprintf("the command has no timeout and was still running at the op's deadline_at, %d s after it started; it was ended", timeout)
	case byDeadline:
		message = fmt.Sprintf("the command's timeout of %d s runs past the op's deadline_at; it was still running at the deadline, %d s after it started, and was ended", p.Timeout, timeout)
	}
	return &protocol.ResultError{Class: ClassExecTimeout, Message: message}
}

// ExecCapture collects the two output streams of one exec under OutputCap and
// the payload's upload slots.
type ExecCapture struct {
	stdout, stderr *outputBuffer
}

// NewExecCapture is the capture of an exec with payload p.
func NewExecCapture(p ExecPayload) *ExecCapture {
	return &ExecCapture{stdout: newOutputBuffer(p.Uploads.slot("stdout")), stderr: newOutputBuffer(p.Uploads.slot("stderr"))}
}

// Stdout and Stderr are where the command's streams are written.
func (c *ExecCapture) Stdout() io.Writer { return c.stdout }
func (c *ExecCapture) Stderr() io.Writer { return c.stderr }

// Close removes the spool files of a stream that went over the cap.
func (c *ExecCapture) Close() {
	c.stdout.close()
	c.stderr.close()
}

// Fill puts the streams into the result: inline up to the cap, or uploaded to the
// stream's slot, with the `*_truncated` flags in `data`.
func (c *ExecCapture) Fill(ctx context.Context, u Uploading, r *protocol.Result) {
	r.Data = map[string]any{
		"stdout_truncated": c.stdout.truncated,
		"stderr_truncated": c.stderr.truncated,
	}
	r.Stdout = streamResult(ctx, u, "stdout", c.stdout, r.Data)
	r.Stderr = streamResult(ctx, u, "stderr", c.stderr, r.Data)
}

// streamResult is one stream of an exec's result. A stream that went over the
// cap into its spool is uploaded to its slot and named in data.uploads, and then
// has no inline text. When the upload fails, the result carries the first
// OutputCap bytes, as it does without a slot, marks the stream truncated, and
// says why in data.upload_errors.
func streamResult(ctx context.Context, u Uploading, name string, buf *outputBuffer, data map[string]any) *string {
	if buf.spooled() {
		err := u.upload(ctx, buf.slot, buf.file)
		if err == nil {
			addEntry(data, "uploads", name, uploaded(buf.slot, buf.file.n))
			return nil
		}
		u.logger().Warn("uploading the output of an exec failed; its first bytes are returned instead", "stream", name, "error", err)
		addEntry(data, "upload_errors", name, "uploading the "+name+" failed: "+err.Error())
		data[name+"_truncated"] = true
	} else if buf.err != nil {
		u.logger().Warn("spooling the output of an exec failed; its first bytes are returned instead", "stream", name, "error", buf.err)
		addEntry(data, "upload_errors", name, "spooling the "+name+" for its upload failed: "+buf.err.Error())
	}
	text := buf.inline()
	return &text
}

func addEntry(data map[string]any, key, name string, value any) {
	entries, _ := data[key].(map[string]any)
	if entries == nil {
		entries = map[string]any{}
		data[key] = entries
	}
	entries[name] = value
}

// LogsResult is the result of `logs` for the tail read from the file, whose size
// was size: a tail shorter than the file is cut, and starts on a whole rune.
func LogsResult(tail []byte, size int64) protocol.Result {
	cut := int64(len(tail)) < size
	if cut {
		tail = trimPartialRuneStart(tail)
	}
	return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{
		"tail":      strings.ToValidUTF8(string(tail), "\uFFFD"),
		"size":      size,
		"truncated": cut,
	}}
}

// ReadTail reads r to its end and keeps its last limit bytes.
func ReadTail(r io.Reader, limit int64) ([]byte, error) { return readTail(r, limit) }

// ReadFileOutput is `read_file`'s answer for a regular file of the given size that
// open reads: the content inline up to OutputCap, the content uploaded to the
// payload's slot above it, and `file_too_large` when no slot can take it. It is
// the policy of Environment.readFile, for a backend that reads the file itself.
func ReadFileOutput(ctx context.Context, u Uploading, p ReadFilePayload, size int64, open func() (io.ReadCloser, error)) protocol.Result {
	slot := p.Uploads.slot("content")
	large := false
	switch {
	case size <= OutputCap:
	case slot == nil:
		return protocol.ErrorResult(ClassFileTooLarge, fmt.Sprintf("%s is %d bytes, over the %d-byte limit of read_file, and the op offers no upload for it", p.Path, size, OutputCap))
	case size > slot.MaxBytes:
		return protocol.ErrorResult(ClassFileTooLarge, fmt.Sprintf("%s is %d bytes, over the %d-byte limit of an upload", p.Path, size, slot.MaxBytes))
	default:
		large = true
	}
	f, err := open()
	if err != nil {
		return protocol.ErrorResult(ClassReadFailed, fmt.Sprintf("reading %s failed: %v", p.Path, err))
	}
	defer f.Close()
	if !large {
		content, err := io.ReadAll(io.LimitReader(f, OutputCap+1))
		if err != nil {
			return protocol.ErrorResult(ClassReadFailed, fmt.Sprintf("reading %s failed: %v", p.Path, err))
		}
		if len(content) > OutputCap {
			return protocol.ErrorResult(ClassFileTooLarge, fmt.Sprintf("%s is over the %d-byte limit of read_file", p.Path, OutputCap))
		}
		return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{
			"content": base64.StdEncoding.EncodeToString(content),
			"size":    len(content),
		}}
	}
	file, err := newSpool()
	if err != nil {
		return protocol.ErrorResult(ClassReadFailed, "spooling the file for its upload failed: "+err.Error())
	}
	defer file.Close()
	if _, err := io.Copy(file, io.LimitReader(f, slot.MaxBytes+1)); err != nil {
		return protocol.ErrorResult(ClassReadFailed, fmt.Sprintf("reading %s failed: %v", p.Path, err))
	}
	if file.n > slot.MaxBytes {
		return protocol.ErrorResult(ClassFileTooLarge, fmt.Sprintf("%s grew past the %d-byte limit of an upload while it was read", p.Path, slot.MaxBytes))
	}
	if err := u.upload(ctx, slot, file); err != nil {
		u.logger().Warn("uploading a file failed", "path", p.Path, "error", err)
		return protocol.ErrorResult(ClassFileTooLarge, fmt.Sprintf("%s is %d bytes, over the %d-byte limit of read_file, and uploading it failed: %v", p.Path, file.n, OutputCap, err))
	}
	return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{
		"size":    file.n,
		"uploads": map[string]any{"content": uploaded(slot, file.n)},
	}}
}

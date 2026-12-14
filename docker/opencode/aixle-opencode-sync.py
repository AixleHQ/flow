#!/usr/bin/env python3
"""Copy OpenCode's credentials and usage out of its SQLite database for Flow.

OpenCode keeps credentials in the `credential` table of its database, next to its sessions,
and renews OAuth tokens in place. The watcher can only post files, so this writes the rows,
in the shape `opencode auth export` prints, to a file whenever one changes
(Agents::OpencodeAdapter#writeback_file_paths). The image build compares this output with
`opencode auth export` (docker/opencode/Dockerfile), so a release that changes the table
fails the build instead of the write-back.

It also writes each OpenCode session's token and cost totals (`session_v2`) to a file the
session's cleanup collects (Agents::OpencodeAdapter#collect_usage), and appends the
conversation to a JSONL file the session page reads as a chat (Sessions::Chat::OpencodeTranscript):
one line for each message and part of a top-level session, again each time OpenCode updates
it, so the last copy of a message or part is the current one. The file is only ever appended
to, because the page reads what was added since its last read. On SIGTERM, which cleanup
sends before it reads the logs (Agents::OpencodeAdapter#telemetry_flush_process), it writes
all three once more and exits.

Usage: aixle-opencode-sync [--once] [--db PATH] [--out PATH] [--usage-out PATH]
                           [--chat-out PATH] [--interval SECONDS]
"""

import argparse
import json
import os
import signal
import sqlite3
import sys
import tempfile
import time

HOME = os.path.expanduser("~")
DEFAULT_DB = os.path.join(HOME, ".local/share/opencode/opencode.db")
DEFAULT_OUT = os.path.join(HOME, ".aixle/opencode-credential.json")
DEFAULT_USAGE_OUT = os.path.join(HOME, ".aixle/opencode-usage.json")
DEFAULT_CHAT_OUT = os.path.join(HOME, ".aixle/opencode-chat.jsonl")

CREDENTIALS = "SELECT id, integration_id, label, active, value, time_updated FROM credential ORDER BY time_created, id"
# A session whose model came from the config rather than a pick in OpenCode has no model in
# session_v2 (measured on 2.5.1); its assistant messages name it, so the latest one stands in.
USAGE = (
    "SELECT s.id, s.parent_id, COALESCE(s.model, (SELECT json_extract(m.data, '$.model') FROM session_message m "
    "WHERE m.session_id = s.id AND m.type = 'assistant' AND json_extract(m.data, '$.model') IS NOT NULL "
    "ORDER BY m.seq DESC LIMIT 1)), s.cost, s.tokens_input, s.tokens_output, s.tokens_reasoning, "
    "s.tokens_cache_read, s.tokens_cache_write, s.time_created, s.time_updated FROM session_v2 s "
    "ORDER BY s.time_created, s.id"
)
# A subagent's session (`parent_id`) is the parent's `task` call, not more of the chat. Rows are
# taken from the newest update already written on, since one millisecond can hold more than
# one update.
MESSAGES = (
    "SELECT m.id, m.session_id, m.type, m.seq, m.time_updated, m.data FROM session_message m "
    "JOIN session_v2 s ON s.id = m.session_id WHERE s.parent_id IS NULL AND m.time_updated >= ?"
)
PARTS = (
    "SELECT p.message_id, p.ordinal, p.session_id, p.type, p.time_updated, p.data, m.seq FROM session_part p "
    "JOIN session_message m ON m.id = p.message_id JOIN session_v2 s ON s.id = p.session_id "
    "WHERE s.parent_id IS NULL AND p.time_updated >= ?"
)


def query(db_path, sql):
    if not os.path.exists(db_path):
        return []
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=5)
    try:
        return conn.execute(sql).fetchall()
    except sqlite3.OperationalError:
        return []
    finally:
        conn.close()


def credentials(db_path):
    rows = query(db_path, CREDENTIALS)
    stamp = tuple((row[0], row[5]) for row in rows)
    entries = [
        {"id": row[0], "integrationID": row[1], "label": row[2], "active": bool(row[3]), "value": json.loads(row[4])}
        for row in rows
    ]
    return stamp, entries


def usage(db_path):
    rows = query(db_path, USAGE)
    stamp = tuple((row[0], row[10]) for row in rows)
    entries = [
        {
            "id": row[0],
            "parentID": row[1],
            "model": json.loads(row[2]) if row[2] else None,
            "cost": row[3] or 0,
            "tokens": {
                "input": row[4] or 0,
                "output": row[5] or 0,
                "reasoning": row[6] or 0,
                "cacheRead": row[7] or 0,
                "cacheWrite": row[8] or 0,
            },
            "timeCreated": row[9],
            "timeUpdated": row[10],
        }
        for row in rows
    ]
    return stamp, entries


class Chat:
    """What of the conversation has been written: each message's and part's last update.

    A restarted sync reads that back from the file, so it does not write it all again."""

    def __init__(self, path):
        self.path = path
        self.written = {}
        self.since = 0
        if os.path.exists(path):
            with open(path) as handle:
                for line in handle:
                    try:
                        record = json.loads(line)
                    except ValueError:
                        continue
                    self.remember(self.key(record), record.get("updated", 0))

    @staticmethod
    def key(record):
        if "message" in record:
            return ("m", record["message"]["id"])
        return ("p", record["part"]["message"], record["part"]["ordinal"])

    def remember(self, key, updated):
        self.written[key] = updated
        self.since = max(self.since, updated)

    def lines(self, db_path):
        if not os.path.exists(db_path):
            return []
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=5)
        try:
            messages = conn.execute(MESSAGES, (self.since,)).fetchall()
            parts = conn.execute(PARTS, (self.since,)).fetchall()
        except sqlite3.OperationalError:
            return []
        finally:
            conn.close()

        rows = []
        for mid, session, kind, seq, updated, data in messages:
            record = {"message": {"id": mid, "session": session, "type": kind, "seq": seq, "data": decoded(data)},
                      "updated": updated}
            rows.append(((seq, -1), updated, record))
        for mid, ordinal, session, kind, updated, data, seq in parts:
            record = {"part": {"message": mid, "ordinal": ordinal, "session": session, "type": kind, "data": decoded(data)},
                      "updated": updated}
            rows.append(((seq, ordinal), updated, record))

        lines = []
        for _order, updated, record in sorted(rows, key=lambda row: row[0]):
            key = self.key(record)
            if self.written.get(key) == updated:
                continue
            self.remember(key, updated)
            lines.append(json.dumps(record, separators=(",", ":")) + "\n")
        return lines

    def append(self, db_path):
        lines = self.lines(db_path)
        if not lines:
            return
        os.makedirs(os.path.dirname(self.path), mode=0o700, exist_ok=True)
        fd = os.open(self.path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with os.fdopen(fd, "a") as handle:
            handle.write("".join(lines))


def decoded(data):
    """A row's JSON, or {} for one that is not: a row that cannot be read must not hold back the rows after it."""
    try:
        return json.loads(data)
    except (TypeError, ValueError):
        return {}


def write_atomically(path, entries):
    directory = os.path.dirname(path)
    os.makedirs(directory, mode=0o700, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".opencode-sync.")
    try:
        with os.fdopen(fd, "w") as handle:
            json.dump(entries, handle)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


class Sync:
    def __init__(self, args):
        self.args = args
        self.stamps = {}
        self.chat = Chat(args.chat_out)

    def copy(self, name, reader, out):
        stamp, entries = reader(self.args.db)
        if stamp and stamp != self.stamps.get(name):
            write_atomically(out, entries)
            self.stamps[name] = stamp

    def once(self):
        for name, reader, out in (
            ("credential", credentials, self.args.out),
            ("usage", usage, self.args.usage_out),
        ):
            try:
                self.copy(name, reader, out)
            except (sqlite3.Error, OSError, ValueError) as error:
                print(f"aixle-opencode-sync: {name}: {error}", file=sys.stderr)
        try:
            self.chat.append(self.args.db)
        except (sqlite3.Error, OSError, ValueError) as error:
            print(f"aixle-opencode-sync: chat: {error}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--once", action="store_true", help="print the credential rows to stdout and exit")
    parser.add_argument("--db", default=os.environ.get("OPENCODE_DB", DEFAULT_DB))
    parser.add_argument("--out", default=DEFAULT_OUT)
    parser.add_argument("--usage-out", default=DEFAULT_USAGE_OUT)
    parser.add_argument("--chat-out", default=DEFAULT_CHAT_OUT)
    parser.add_argument("--interval", type=float, default=3.0)
    args = parser.parse_args()

    if args.once:
        _, entries = credentials(args.db)
        json.dump(entries, sys.stdout)
        return

    sync = Sync(args)

    def finish(_signum, _frame):
        sync.once()
        sys.exit(0)

    signal.signal(signal.SIGTERM, finish)
    while True:
        sync.once()
        time.sleep(args.interval)


if __name__ == "__main__":
    main()

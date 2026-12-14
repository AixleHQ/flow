#!/usr/bin/env python3
"""Append Cursor's conversations, which it keeps in SQLite, to JSONL files the session page reads.

Cursor keeps each chat in ~/.cursor/chats/<workspace hash>/<chat id>/store.db: a table of blobs
named by the hash of their content, and a meta row naming the newest root blob. The root is a
protobuf message whose field 1 lists the chat's messages in order, each the hash of a blob that
holds one message in the AI SDK's JSON shape ({role, content: [...]}). The meta row also holds
the chat's blob encryption key; only the messages leave the database.

Each chat goes to ~/.aixle/cursor-chat/<chat id>.jsonl (Sessions::Chat::CursorTranscript), one
line per message, appended:

  {"chat": id, "index": n, "message": {...}}

Cursor's system prompt is not part of the chat and is left out. A state file beside it keeps
the hashes written, so a run appends only what is new. When the
chat's list no longer starts with them (Cursor summarized the conversation and started the list
again), the run writes {"chat": id, "rewind": n} and the messages from n on.

Run before each read of a live session (Sessions::Chat::Reader) and once at cleanup
(Agents::CursorCliAdapter#chat_export_command). A lock keeps two runs from interleaving.

Usage: aixle-cursor-chat [--home PATH]
"""

import argparse
import fcntl
import glob
import json
import os
import sqlite3
import sys
import tempfile
import time

HASH_BYTES = 32
LOCK_SECONDS = 5
# What the chat never shows and most of a message's bytes are: a tool result's copy of its
# result (with any image in it), the provider's request options, a thought's signature.
DROPPED = ("experimental_content", "providerOptions", "providerMetadata", "signature")


def varint(data, pos):
    value = shift = 0
    while True:
        byte = data[pos]
        pos += 1
        value |= (byte & 0x7F) << shift
        shift += 7
        if byte < 0x80:
            return value, pos


def message_hashes(root):
    """The hashes in the root's field 1, in order. Other fields are skipped by wire type."""
    hashes, pos = [], 0
    while pos < len(root):
        key, pos = varint(root, pos)
        field, wire = key >> 3, key & 7
        if wire == 0:
            _, pos = varint(root, pos)
        elif wire == 1:
            pos += 8
        elif wire == 2:
            length, pos = varint(root, pos)
            if field == 1 and length == HASH_BYTES:
                hashes.append(root[pos:pos + length].hex())
            pos += length
        elif wire == 5:
            pos += 4
        else:
            raise ValueError(f"wire type {wire}")
    return hashes


def read_chat(db_path):
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=5)
    try:
        row = conn.execute("SELECT value FROM meta WHERE key = '0'").fetchone()
        if not row:
            return None, []
        meta = json.loads(bytes.fromhex(row[0]))
        root = conn.execute("SELECT data FROM blobs WHERE id = ?", (meta["latestRootBlobId"],)).fetchone()
        if not root:
            return meta.get("agentId"), []
        hashes = message_hashes(bytes(root[0]))
        blobs = {}
        for start in range(0, len(hashes), 500):
            chunk = hashes[start:start + 500]
            marks = ",".join("?" * len(chunk))
            blobs.update(conn.execute(f"SELECT id, data FROM blobs WHERE id IN ({marks})", chunk).fetchall())
        return meta.get("agentId"), [(h, blobs.get(h)) for h in hashes]
    finally:
        conn.close()


def decoded(data):
    if data is None:
        return None
    try:
        message = json.loads(bytes(data))
    except ValueError:
        return None
    if not isinstance(message, dict) or "role" not in message:
        return None
    message = {key: value for key, value in message.items() if key not in DROPPED}
    if isinstance(message.get("content"), list):
        message["content"] = [
            {key: value for key, value in part.items() if key not in DROPPED} if isinstance(part, dict) else part
            for part in message["content"]
        ]
    return message


def export(db_path, out_dir):
    chat_id, messages = read_chat(db_path)
    if not chat_id or not messages:
        return
    out = os.path.join(out_dir, f"{chat_id}.jsonl")
    state_path = os.path.join(out_dir, f".{chat_id}.state")
    written = []
    if os.path.exists(state_path) and os.path.exists(out):
        with open(state_path) as handle:
            written = json.load(handle)

    hashes = [h for h, _ in messages]
    same = 0
    while same < min(len(written), len(hashes)) and written[same] == hashes[same]:
        same += 1
    if same == len(written) == len(hashes):
        return

    lines = []
    if same < len(written):
        lines.append({"chat": chat_id, "rewind": same})
    for index in range(same, len(messages)):
        message = decoded(messages[index][1])
        if message is not None and message["role"] != "system":
            lines.append({"chat": chat_id, "index": index, "message": message})

    fd = os.open(out, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    with os.fdopen(fd, "a") as handle:
        handle.write("".join(json.dumps(line, separators=(",", ":")) + "\n" for line in lines))

    fd, tmp = tempfile.mkstemp(dir=out_dir, prefix=".cursor-chat.")
    with os.fdopen(fd, "w") as handle:
        json.dump(hashes, handle)
    os.replace(tmp, state_path)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--home", default=os.path.expanduser("~"))
    args = parser.parse_args()

    out_dir = os.path.join(args.home, ".aixle/cursor-chat")
    os.makedirs(out_dir, mode=0o700, exist_ok=True)
    with os.fdopen(os.open(os.path.join(out_dir, ".lock"), os.O_WRONLY | os.O_CREAT, 0o600), "w") as lock:
        deadline = time.monotonic() + LOCK_SECONDS
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() > deadline:
                    return
                time.sleep(0.05)
        for db_path in sorted(glob.glob(os.path.join(args.home, ".cursor/chats/*/*/store.db"))):
            try:
                export(db_path, out_dir)
            except (sqlite3.Error, OSError, ValueError, KeyError, IndexError) as error:
                print(f"aixle-cursor-chat: {db_path}: {error}", file=sys.stderr)


if __name__ == "__main__":
    main()

#!/bin/bash
# Places the kit of this image on the machine (runner-host-mode.md §3.2, §11.3
# D-20b-5, D-20b-6): the CLI directory of the runtime and the shim, in one tree.
#
#   kit-build.sh <kit directory under the machine's root as this container sees it>
#
# The runner runs it as a one-shot container of the session's image with the
# machine's root at /host, e.g. `kit-build.sh /host/opt/aixle/kits/<digest>`. The
# tree is built under a temporary name and renamed into place, so a kit that
# exists is a whole one. The paths come from /opt/aixle/kit.manifest, which each
# runtime's image ships:
#
#   copy <path>   a file or directory of the image, kept at the same path in the kit
#   path <dir>    a directory of the kit that goes on the agent's PATH
#   node          the runtime needs node; the kit carries the image's, with libatomic
#
# kit.copied lists the copied paths: the runner links those under the runtime's
# HOME into the agent's home on the machine, where the CLI looks for them.
#
# `bin/node` in the kit is a wrapper that finds libatomic next to it, so the
# template needs neither.
set -euo pipefail

dest="${1:?usage: kit-build.sh <kit directory>}"
manifest=/opt/aixle/kit.manifest

if [ -f "$dest/kit.path" ]; then
    echo "kit exists: $dest"
    exit 0
fi

tmp="${dest}.tmp-$$"
rm -rf "$tmp"
mkdir -p "$tmp/host-bin" "$tmp/bin" "$tmp/lib"
trap 'rm -rf "$tmp"' EXIT

copied=()
needs_node=false
: > "$tmp/kit.path"
: > "$tmp/kit.copied"
while read -r verb arg; do
    case "$verb" in
        ''|\#*) ;;
        copy)
            [ -e "$arg" ] || { echo "kit-build: $arg is not in the image" >&2; exit 1; }
            mkdir -p "$tmp$(dirname "$arg")"
            cp -a "$arg" "$tmp$arg"
            copied+=("$arg")
            echo "$arg" >> "$tmp/kit.copied"
            ;;
        path) echo "$arg" >> "$tmp/kit.path" ;;
        node) needs_node=true ;;
        *) echo "kit-build: unknown line in $manifest: $verb $arg" >&2; exit 1 ;;
    esac
done < "$manifest"

# A link into a copied path is absolute in the image and would point at the
# machine's own path here: make it relative inside the kit.
for root in "${copied[@]}"; do
    while IFS= read -r -d '' link; do
        target="$(readlink "$link")"
        case "$target" in
            /*)
                if [ -e "$tmp$target" ]; then
                    ln -sfn "$(realpath -m --relative-to="$(dirname "$link")" "$tmp$target")" "$link"
                fi
                ;;
        esac
    done < <(find "$tmp$root" -type l -print0)
done

if $needs_node; then
    node_bin="$(readlink -f "$(command -v node)")"
    atomic="$(ldconfig -p | awk '/libatomic\.so\.1 / && !found { print $NF; found = 1 }')"
    mkdir -p "$tmp/libexec"
    cp "$node_bin" "$tmp/libexec/node"
    [ -z "$atomic" ] || cp -L "$atomic" "$tmp/lib/libatomic.so.1"
    cat > "$tmp/bin/node" <<'WRAP'
#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
LD_LIBRARY_PATH="$here/../lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" exec "$here/../libexec/node" "$@"
WRAP
    chmod 0755 "$tmp/bin/node"
    { echo /bin; cat "$tmp/kit.path"; } > "$tmp/kit.path.new" && mv "$tmp/kit.path.new" "$tmp/kit.path"
fi

# The shim and what the CLI loads on the machine: the HTTP/2 logger and the
# redaction it needs beside it (D-20b-9), and the NSS import.
cp -a /opt/aixle/host-bin/. "$tmp/host-bin/"
# `gh` for the machine: the image's wrapper (docker/base/git/gh-aixle), which finds
# the machine's own gh behind it on PATH and hands it the session's credential.
[ -x /usr/local/bin/gh ] || { echo "kit-build: /usr/local/bin/gh (the gh wrapper) is not in the image" >&2; exit 1; }
cp /usr/local/bin/gh "$tmp/host-bin/gh"
cp /opt/mitm/http2-logger.js /opt/mitm/aixle-redact.js /opt/mitm/nss-trust-mitm-ca.sh "$tmp/host-bin/"

# Root's, read-only to the agent by mode (§3.2).
chown -R 0:0 "$tmp"
chmod -R go+rX,go-w "$tmp"
rm -rf "$dest"
mv "$tmp" "$dest"
trap - EXIT
echo "kit placed: $dest"

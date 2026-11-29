#!/usr/bin/env bash
set -Eeuo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT=$(mktemp -d); trap 'rm -rf "$TEST_ROOT"' EXIT
FAKE_BIN="$TEST_ROOT/bin"; mkdir -p "$FAKE_BIN"
export REAL_NODE=$(command -v node) REAL_GIT=$(command -v git)
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.test GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.test
cat >"$FAKE_BIN/node" <<'NODE'
#!/usr/bin/env bash
if [[ "${1:-}" == -p ]]; then echo 22.19.0; else exec "$REAL_NODE" "$@"; fi
NODE
cat >"$FAKE_BIN/npm" <<'NPM'
#!/usr/bin/env bash
set -e
prefix=''; previous=''
for argument in "$@"; do [[ "$previous" != --prefix ]] || prefix=$argument; previous=$argument; done
if [[ "$*" == *' run build'* ]]; then
 [[ "${FAIL_BUILD:-}" != yes ]] || exit 31
 printf 'new plugin\n' >"$prefix/main.js"
 [[ "${MISSING_BUILD:-}" == yes ]] || printf 'new styles\n' >"$prefix/styles.css"
 printf '{"id":"pi-plugin"}\n' >"$prefix/manifest.json"
fi
NPM
cat >"$FAKE_BIN/pi" <<'PI'
#!/usr/bin/env bash
exit 0
PI
cat >"$FAKE_BIN/git" <<'GIT'
#!/usr/bin/env bash
set -e
# Only replace the external pinned build checkout; all vault Git is real.
if [[ "${1:-}" == init && "${2:-}" == *'/obsidian-ai-starter.'*'/obsidian-pi-plugin' ]]; then mkdir -p "$2"; exit 0; fi
if [[ "${1:-}" == -C && "${2:-}" == *'/obsidian-ai-starter.'*'/obsidian-pi-plugin' ]]; then
 [[ "${3:-}" != apply || "${FAIL_PATCH:-}" != yes ]] || exit 32
 exit 0
fi
exec "$REAL_GIT" "$@"
GIT
cat >"$FAKE_BIN/cp" <<'CP'
#!/usr/bin/env bash
if [[ "${FAIL_COPY:-}" == yes && "$*" == *'styles.css'* && "$*" == *'.install-'* ]]; then
 if [[ "${LATER_EDIT:-}" == yes ]]; then echo later-user-edit > "$LATER_TARGET"; fi
 exit 33
fi
exec /bin/cp "$@"
CP
chmod +x "$FAKE_BIN/"*
export PATH="$FAKE_BIN:$PATH"
new_case() { V="$TEST_ROOT/$1/My Vault"; mkdir -p "$V/.obsidian/plugins/pi-plugin"; D="$V/.obsidian/plugins/pi-plugin"; LOG="$TEST_ROOT/$1/log"; }
run() { bash "$ROOT_DIR/scripts/setup.sh" --vault "$V" "$@" >"$LOG" 2>&1; }
old() { echo old-main >"$D/main.js"; echo old-style >"$D/styles.css"; echo '{"id":"old"}' >"$D/manifest.json"; echo unrelated >"$D/custom.txt"; }
unchanged() { test "$(cat "$D/main.js")" = old-main; test "$(cat "$D/styles.css")" = old-style; test "$(cat "$D/manifest.json")" = '{"id":"old"}'; test "$(cat "$D/custom.txt")" = unrelated; }
refuse() { if run "$@"; then cat "$LOG"; echo 'expected failure'; exit 1; fi; ! grep -q 'Setup complete' "$LOG"; }
new_case new; run
for f in main.js styles.css manifest.json data.json; do test -s "$D/$f"; done
new_case custom; old; echo '{"defaultProvider":"custom","persistSessions":false,"thinkingLevel":"high","custom":{"a":1}}' >"$D/data.json"; run; run
"$REAL_NODE" - "$D/data.json" <<'NODE'
const d=require(process.argv[2]); if(d.defaultProvider!=='custom'||d.persistSessions!==false||d.thinkingLevel!=='high'||d.custom.a!==1||!d.piBinaryPath||d.sessionSaveDir!=='Pi-Sessions')process.exit(1);
NODE
test "$(cat "$D/custom.txt")" = unrelated
new_case badjson; old; echo '{bad' >"$D/data.json"; refuse; unchanged; test "$(cat "$D/data.json")" = '{bad'
new_case patch; old; FAIL_PATCH=yes refuse; unchanged
new_case build; old; FAIL_BUILD=yes refuse; unchanged
new_case missing; old; MISSING_BUILD=yes refuse; unchanged
new_case copy; old; echo '{"custom":1}' >"$D/data.json"; FAIL_COPY=yes refuse; unchanged; test "$(cat "$D/data.json")" = '{"custom":1}'
new_case later; old; echo '{"custom":1}' >"$D/data.json"; export LATER_TARGET="$D/main.js"; FAIL_COPY=yes LATER_EDIT=yes refuse
 test "$(cat "$D/main.js")" = later-user-edit; test "$(cat "$D/styles.css")" = old-style; test "$(cat "$D/data.json")" = '{"custom":1}'
new_case branch; git -C "$V" init -q -b notes; echo note >"$V/n.md"; git -C "$V" add n.md; git -C "$V" commit -qm initial; git -C "$V" branch main; MAIN=$(git -C "$V" rev-parse main); R="$TEST_ROOT/branch/remote.git"; git init --bare -q "$R"
printf 'push\n' | run --github-url "$R" --push
test "$(git -C "$V" symbolic-ref --short HEAD)" = notes; test "$(git -C "$V" rev-parse main)" = "$MAIN"; test "$(git --git-dir="$R" rev-parse notes)" = "$(git -C "$V" rev-parse notes)"
new_case cancel; R="$TEST_ROOT/cancel/remote.git"; git init --bare -q "$R"; printf 'cancel\n' | refuse --github-url "$R" --push; test -z "$(git --git-dir="$R" show-ref)"
new_case reject; R="$TEST_ROOT/reject/remote.git"; git init --bare -q "$R"; printf '#!/bin/sh\nexit 1\n' >"$R/hooks/pre-receive"; chmod +x "$R/hooks/pre-receive"; printf 'push\n' | refuse --github-url "$R" --push; git -C "$V" rev-parse HEAD >/dev/null
new_case dirty; git -C "$V" init -q; echo note >"$V/n.md"; git -C "$V" add n.md; BEFORE=$(git -C "$V" write-tree); R="$TEST_ROOT/dirty/remote.git"; git init --bare -q "$R"; refuse --github-url "$R" --push; test "$BEFORE" = "$(git -C "$V" write-tree)"
new_case origin; git -C "$V" init -q; git -C "$V" remote add origin wrong; refuse --github-url nowhere --push; test "$(git -C "$V" remote get-url origin)" = wrong; test ! -e "$V/.gitignore"
new_case nonempty; git -C "$V" init -q -b notes; echo note >"$V/n.md"; git -C "$V" add n.md; git -C "$V" commit -qm note; R="$TEST_ROOT/nonempty/remote.git"; git init --bare -q "$R"; git -C "$V" push -q "$R" HEAD:main
BEFORE=$(git -C "$V" rev-parse HEAD); refuse --github-url "$R" --push; test "$(git -C "$V" rev-parse HEAD)" = "$BEFORE"; test ! -e "$V/.gitignore"
new_case detached; git -C "$V" init -q; echo note >"$V/n.md"; git -C "$V" add n.md; git -C "$V" commit -qm note; git -C "$V" checkout -q --detach; R="$TEST_ROOT/detached/remote.git"; git init --bare -q "$R"; refuse --github-url "$R" --push; ! git -C "$V" symbolic-ref -q HEAD; test ! -e "$V/.gitignore"
echo 'macOS installer fixtures passed (15 isolated cases; real Node merge and vault Git)'

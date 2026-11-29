#!/usr/bin/env bash

set -Eeuo pipefail

PI_VERSION="0.82.1"
VAULT_PACKAGE_VERSION="0.2.3"
PLUGIN_REF="3ccd701160009d256528ee7794e80ee95b380a74"
PLUGIN_REPOSITORY="https://github.com/sigilmakes/obsidian-pi-plugin.git"
MIN_NODE_VERSION="22.19.0"

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
PATCH_FILE="$ROOT_DIR/patches/obsidian-pi-plugin-cross-platform.patch"

VAULT_PATH=""
GITHUB_URL=""
PUSH_TO_GITHUB="false"
BUILD_ROOT=""
PUBLISH_STARTED=false
PUBLISHED=()
DEST_DIR=""
CANDIDATE_DIR=""
OLD_DIR=""

log() {
  printf '  %s\n' "$1"
}

ok() {
  printf '  OK  %s\n' "$1"
}

die() {
  printf '  ERR %s\n' "$1" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Obsidian AI Starter — macOS setup

Usage:
  ./scripts/setup.sh --vault "/absolute/path/to/vault"

Optional private GitHub backup:
  ./scripts/setup.sh \
    --vault "/absolute/path/to/vault" \
    --github-url "https://github.com/username/private-vault.git" \
    --push

Options:
  --vault PATH         Absolute path to an existing Obsidian vault
  --github-url URL     Empty private GitHub repository for the initial backup
  --push               Preview, confirm, then push the vault to GitHub
  -h, --help           Show this help
EOF
}

cleanup() {
  local status=$? file target
  trap - EXIT
  if [[ "$PUBLISH_STARTED" == true ]]; then
    for file in "${PUBLISHED[@]}"; do
      target="$DEST_DIR/$file"
      # Roll back only content still owned by this run; preserve later edits/deletions.
      if [[ -f "$target" ]] && cmp -s "$target" "$CANDIDATE_DIR/$file"; then
        if [[ -f "$OLD_DIR/$file" ]]; then
          if cp "$OLD_DIR/$file" "$DEST_DIR/.restore-$file-$$" && mv -f "$DEST_DIR/.restore-$file-$$" "$target"; then :
          else printf '  ERR Could not restore %s; backup retained at %s\n' "$target" "$OLD_DIR" >&2; BUILD_ROOT=''; fi
        else rm -f -- "$target"; fi
      else
        printf '  ERR Preserved later change to %s; inspect installation manually.\n' "$target" >&2
      fi
    done
  fi
  if [[ -n "$DEST_DIR" && -d "$DEST_DIR" ]]; then
    for file in main.js styles.css manifest.json data.json; do rm -f -- "$DEST_DIR/.install-$file-$$"; done
  fi
  if [[ -n "$BUILD_ROOT" && -d "$BUILD_ROOT" ]]; then rm -rf -- "$BUILD_ROOT"; fi
  exit "$status"
}

trap cleanup EXIT

version_at_least() {
  local actual="$1"
  local required="$2"
  local actual_major actual_minor actual_patch
  local required_major required_minor required_patch

  IFS=. read -r actual_major actual_minor actual_patch <<<"$actual"
  IFS=. read -r required_major required_minor required_patch <<<"$required"

  ((actual_major > required_major)) ||
    ((actual_major == required_major && actual_minor > required_minor)) ||
    ((actual_major == required_major && actual_minor == required_minor && actual_patch >= required_patch))
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "$1 is not installed or not available on PATH."
}

configure_plugin_data() {
  local data_path="$1"
  local pi_binary="$2"

  PI_DATA_PATH="$data_path" PI_BINARY_PATH="$pi_binary" node <<'NODE'
const fs = require("node:fs");

const path = process.env.PI_DATA_PATH;
const piBinaryPath = process.env.PI_BINARY_PATH;
let data = {};

if (fs.existsSync(path)) {
  try {
    data = JSON.parse(fs.readFileSync(path, "utf8"));
    if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("settings must be a JSON object");
  } catch (error) {
    throw new Error(`Cannot parse existing plugin settings at ${path}: ${error.message}`);
  }
}

data.piBinaryPath = piBinaryPath;
for (const [key, value] of Object.entries({
  workingDirectory: "", defaultProvider: "", defaultModel: "",
  sessionSaveDir: "Pi-Sessions", persistSessions: true, thinkingLevel: "medium"
})) {
  if (!Object.prototype.hasOwnProperty.call(data, key)) data[key] = value;
}

fs.writeFileSync(path, `${JSON.stringify(data, null, 2)}\n`, "utf8");
NODE
}

write_gitignore_if_missing() {
  local gitignore_path="$VAULT_PATH/.gitignore"

  if [[ -e "$gitignore_path" ]]; then
    ok "Existing .gitignore preserved"
    return
  fi

  cat >"$gitignore_path" <<'EOF'
.obsidian/workspace.json
.obsidian/workspace-mobile.json
.obsidian/plugins/*/data.json
.trash/
.DS_Store
EOF
  ok "Created a conservative Obsidian .gitignore"
}

push_private_backup() {
  if [[ "$PUSH_TO_GITHUB" != "true" ]]; then
    return 0
  fi
  [[ -n "$GITHUB_URL" ]] || die "--push requires --github-url."

  printf '\n'
  log "Preparing an optional GitHub backup."
  log "Use an empty PRIVATE repository. This script cannot verify repository visibility."

  local existing=false current_branch=main current_origin='' remote_refs top
  if top=$(git -C "$VAULT_PATH" rev-parse --show-toplevel 2>/dev/null); then
    [[ "$top" == "$VAULT_PATH" ]] || die "Vault is inside a parent Git repository."
    existing=true
    current_branch=$(git -C "$VAULT_PATH" symbolic-ref --quiet --short HEAD) || die "Detached HEAD; check out the intended backup branch first."
    git -C "$VAULT_PATH" diff --cached --quiet || die "The vault already has staged Git changes. Commit or unstage them before using --push."
    if git -C "$VAULT_PATH" remote | grep -qx origin; then
      current_origin=$(git -C "$VAULT_PATH" remote get-url --all origin)
      [[ "$current_origin" == "$GITHUB_URL" && "$(git -C "$VAULT_PATH" remote get-url --push --all origin)" == "$GITHUB_URL" ]] || die "Existing origin does not match --github-url."
    fi
  else
    [[ ! -e "$VAULT_PATH/.git" ]] || die "Invalid Git metadata in vault."
  fi
  remote_refs=$(git -C "$VAULT_PATH" ls-remote "$GITHUB_URL") || die "Cannot access the backup remote. Check the URL and Git authentication."
  [[ -z "$remote_refs" ]] || die "The remote is not empty. Refusing to overwrite or merge automatically."

  printf '\nBackup preview (file snapshot; existing history is also pushed on %s):\n' "$current_branch"
  local preview_index="$BUILD_ROOT/backup-preview.index" preview_git="$BUILD_ROOT/backup-preview.git"
  local preview_excludes="$BUILD_ROOT/backup-excludes" original_index
  # Stage into a disposable index to preview actual paths without touching the vault index.
  if [[ -f "$VAULT_PATH/.gitignore" ]]; then : > "$preview_excludes"
  else
    printf '%s\n' '.obsidian/workspace.json' '.obsidian/workspace-mobile.json' '.obsidian/plugins/*/data.json' '.trash/' '.DS_Store' > "$preview_excludes"
  fi
  if [[ "$existing" == true ]]; then
    original_index="$(git -C "$VAULT_PATH" rev-parse --absolute-git-dir)/index"
    [[ ! -f "$original_index" ]] || cp "$original_index" "$preview_index"
    GIT_INDEX_FILE="$preview_index" git -C "$VAULT_PATH" -c "core.excludesFile=$preview_excludes" add -- .
    GIT_INDEX_FILE="$preview_index" git -C "$VAULT_PATH" ls-files
  else
    git init --bare -q "$preview_git"
    git --git-dir="$preview_git" --work-tree="$VAULT_PATH" -c "core.excludesFile=$preview_excludes" add -- .
    git --git-dir="$preview_git" --work-tree="$VAULT_PATH" ls-files
  fi
  log "A conservative .gitignore is created only if missing. Existing history is preserved and will also leave this machine."
  printf '\nPush to %s? Type "push" to continue: ' "$GITHUB_URL"
  local confirmation
  read -r confirmation || confirmation=''
  [[ "$confirmation" == push ]] || die "GitHub backup cancelled. No Git files were staged or pushed by this run."
  if [[ "$existing" == false ]]; then git -C "$VAULT_PATH" init -b main; fi
  git -C "$VAULT_PATH" diff --cached --quiet || die "Index changed during preview; refusing to stage."
  if [[ -z "$current_origin" ]]; then git -C "$VAULT_PATH" remote add origin "$GITHUB_URL"; fi
  write_gitignore_if_missing
  git -C "$VAULT_PATH" add -- .
  if git -C "$VAULT_PATH" diff --cached --quiet; then
    ok "No new vault files to commit"
  else
    git -C "$VAULT_PATH" commit -m "Initial private Obsidian vault backup"
  fi

  git -C "$VAULT_PATH" push -u origin "$current_branch" || die "Push failed. Local commit retained; resolve the remote issue and retry git push -u origin $current_branch."
  ok "Vault pushed to GitHub"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --vault)
      [[ $# -ge 2 ]] || die "--vault requires a path."
      VAULT_PATH="$2"
      shift 2
      ;;
    --github-url)
      [[ $# -ge 2 ]] || die "--github-url requires a URL."
      GITHUB_URL="$2"
      shift 2
      ;;
    --push)
      PUSH_TO_GITHUB="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1"
      ;;
  esac
done

printf '\nObsidian AI Starter — macOS setup\n\n'

[[ "$(uname -s)" == "Darwin" ]] || die "This script supports macOS only. Use scripts/setup.ps1 on Windows."
[[ -n "$VAULT_PATH" ]] || die "--vault is required. Run with --help for usage."
[[ -d "$VAULT_PATH" ]] || die "Vault path not found: $VAULT_PATH"
[[ -d "$VAULT_PATH/.obsidian" ]] || die "The selected folder is not an Obsidian vault: .obsidian is missing."
VAULT_PATH="$(CDPATH= cd -- "$VAULT_PATH" && pwd -P)"
ok "Vault verified: $VAULT_PATH"

require_command node
require_command npm
require_command git

NODE_VERSION="$(node -p 'process.versions.node')"
version_at_least "$NODE_VERSION" "$MIN_NODE_VERSION" ||
  die "Node.js $MIN_NODE_VERSION or newer is required. Found $NODE_VERSION."
ok "Node.js $NODE_VERSION"

log "Installing Pi $PI_VERSION..."
npm install -g --ignore-scripts "@earendil-works/pi-coding-agent@$PI_VERSION"
PI_BINARY="$(command -v pi)"
[[ -x "$PI_BINARY" ]] || die "Pi installed but no executable was found on PATH."
ok "Pi installed at $PI_BINARY"

log "Installing pi-obsidian-vault $VAULT_PACKAGE_VERSION..."
pi install "npm:pi-obsidian-vault@$VAULT_PACKAGE_VERSION"
ok "Vault tools installed"

[[ -f "$PATCH_FILE" ]] || die "Required patch not found: $PATCH_FILE"
BUILD_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/obsidian-ai-starter.XXXXXX")"
PLUGIN_DIR="$BUILD_ROOT/obsidian-pi-plugin"

log "Fetching the pinned Obsidian Pi plugin..."
git init "$PLUGIN_DIR" >/dev/null
git -C "$PLUGIN_DIR" remote add origin "$PLUGIN_REPOSITORY"
git -C "$PLUGIN_DIR" fetch --depth 1 origin "$PLUGIN_REF"
git -C "$PLUGIN_DIR" checkout --detach FETCH_HEAD >/dev/null
git -C "$PLUGIN_DIR" apply "$PATCH_FILE"
ok "Plugin source prepared"

log "Building the Obsidian plugin..."
npm --prefix "$PLUGIN_DIR" ci --ignore-scripts
npm --prefix "$PLUGIN_DIR" run build
ok "Plugin built"

DEST_DIR="$VAULT_PATH/.obsidian/plugins/pi-plugin"
CANDIDATE_DIR="$BUILD_ROOT/candidate"
OLD_DIR="$BUILD_ROOT/installed-backup"
mkdir -p "$CANDIDATE_DIR" "$OLD_DIR"
for directory in "$VAULT_PATH/.obsidian" "$VAULT_PATH/.obsidian/plugins" "$DEST_DIR"; do
  [[ ! -L "$directory" ]] || die "Plugin directory is a symlink: $directory"
done
for file in main.js styles.css manifest.json; do
  [[ -f "$PLUGIN_DIR/$file" && ! -L "$PLUGIN_DIR/$file" && -s "$PLUGIN_DIR/$file" ]] || die "Build artifact missing or invalid: $file"
  cp "$PLUGIN_DIR/$file" "$CANDIDATE_DIR/$file"
done
for file in main.js styles.css manifest.json data.json; do
  [[ ! -L "$DEST_DIR/$file" && ( ! -e "$DEST_DIR/$file" || -f "$DEST_DIR/$file" ) ]] || die "Installed target is not an ordinary file: $file"
  if [[ -f "$DEST_DIR/$file" ]]; then cp "$DEST_DIR/$file" "$OLD_DIR/$file"; fi
done
if [[ -f "$OLD_DIR/data.json" ]]; then cp "$OLD_DIR/data.json" "$CANDIDATE_DIR/data.json"; fi
configure_plugin_data "$CANDIDATE_DIR/data.json" "$PI_BINARY"
# Compare the entire managed file set just before the first publication write.
for file in main.js styles.css manifest.json data.json; do
  if [[ -f "$OLD_DIR/$file" ]]; then cmp -s "$OLD_DIR/$file" "$DEST_DIR/$file" || die "Plugin changed while preparing installation: $file"
  else [[ ! -e "$DEST_DIR/$file" ]] || die "Plugin appeared while preparing installation: $file"; fi
done
mkdir -p "$DEST_DIR"
PUBLISH_STARTED=true
for file in main.js styles.css manifest.json data.json; do
  cp "$CANDIDATE_DIR/$file" "$DEST_DIR/.install-$file-$$"
  # Detect edits since the pre-publication comparison for each remaining target.
  if [[ -f "$OLD_DIR/$file" ]]; then cmp -s "$OLD_DIR/$file" "$DEST_DIR/$file" || die "Plugin changed during installation: $file"
  else [[ ! -e "$DEST_DIR/$file" ]] || die "Plugin appeared during installation: $file"; fi
  mv -f "$DEST_DIR/.install-$file-$$" "$DEST_DIR/$file"
  PUBLISHED+=("$file")
done
PUBLISH_STARTED=false
ok "Plugin installed in the vault"

push_private_backup

printf '\nSetup complete.\n'
printf 'Next: open README.md or README.zh-CN.md and finish the steps under "Finish in Obsidian".\n'

#!/usr/bin/env bash
#
# Install agent configuration into each AI tool's native location.
#
#   ./install.sh --dry-run    show every destination, write nothing
#   ./install.sh              install
#   ./install.sh --uninstall  remove only what this script owns
#
# Skills use one schema (name + description in SKILL.md) across Claude Code,
# Codex, and Cursor, so each skill directory is symlinked whole — edit a skill
# and every tool sees it immediately, with room for scripts/ and references/
# alongside SKILL.md. Only Cursor's always-on rule needs tool-specific
# frontmatter, so it is the single generated file; rerun this script after
# editing agents/doctrine/core.md.
#
# Git hooks live under agents/hooks/ and are installed via core.hooksPath.
# They run for every git commit on this machine (any AI tool, any shell) —
# not Cursor-only — unless the caller passes --no-verify.
#
# Claude Code hooks live under agents/claude/hooks/, are linked into
# ~/.claude/hooks/, and are registered by merging one entry into
# ~/.claude/settings.json; the rest of that file is left untouched.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENTS="$ROOT/agents"
CORE="$AGENTS/doctrine/core.md"
HOOKS="$AGENTS/hooks"
HOOKS_DEST="$HOME/.config/git/hooks"
MARKER='^# Working Agreements$'

SKILLS=(post-landing prepare-pr pr-strategy commit-grouping verify-before-done taste-review root-cause concise-validation-messages frappe-site-api)
HOOK_SCRIPTS=(pre-commit prepare-commit-msg commit-msg)
CLAUDE_HOOKS="$AGENTS/claude/hooks"
CLAUDE_HOOK_DEST="$HOME/.claude/hooks/lint-on-edit"

MODE=install
case "${1:-}" in
  --dry-run|-n) MODE=dry ;;
  --uninstall)  MODE=uninstall ;;
  "")           MODE=install ;;
  *) echo "usage: $0 [--dry-run|--uninstall]" >&2; exit 2 ;;
esac

fail=0
say() { printf '%s\n' "$*"; }
rel() { printf '%s' "${1#"$ROOT/"}"; }

# link <src> <dest> — src may be a file or a directory
link() {
  local src=$1 dest=$2
  if [[ ! -e $src ]]; then
    say "  MISSING  $(rel "$src")"; fail=1; return
  fi
  if [[ -L $dest ]]; then
    if [[ $(readlink -f "$dest") == "$(readlink -f "$src")" ]]; then
      say "  ok       $dest"; return
    fi
  elif [[ -e $dest ]]; then
    say "  CONFLICT $dest exists and is not a symlink — left alone"; fail=1; return
  fi
  if [[ $MODE == dry ]]; then
    say "  link     $dest -> $(rel "$src")"; return
  fi
  mkdir -p "$(dirname "$dest")"
  ln -sfn "$src" "$dest"
  say "  linked   $dest"
}

# generate <frontmatter> <body> <dest>
generate() {
  local fm=$1 body=$2 dest=$3
  if [[ ! -e $fm || ! -e $body ]]; then
    say "  MISSING  $(rel "$fm") or $(rel "$body")"; fail=1; return
  fi
  if [[ -e $dest && ! -L $dest ]] && ! grep -q "$MARKER" "$dest" 2>/dev/null; then
    say "  CONFLICT $dest was not written by this script — left alone"; fail=1; return
  fi
  if [[ $MODE == dry ]]; then
    say "  generate $dest ($(basename "$fm") + $(basename "$body"))"; return
  fi
  mkdir -p "$(dirname "$dest")"
  cat "$fm" "$body" > "$dest"
  say "  wrote    $dest"
}

# remove <dest> — only symlinks into this repo, or files this script generated
remove() {
  local dest=$1
  if [[ ! -e $dest && ! -L $dest ]]; then
    say "  absent   $dest"; return
  fi
  if [[ -L $dest ]]; then
    if [[ $(readlink -f "$dest") != "$ROOT"/* ]]; then
      say "  SKIP     $dest points outside the repo"; return
    fi
  elif ! grep -q "$MARKER" "$dest" 2>/dev/null; then
    say "  SKIP     $dest not written by this script"; return
  fi
  if [[ $MODE == dry ]]; then say "  remove   $dest"; return; fi
  rm "$dest"
  rmdir "$(dirname "$dest")" 2>/dev/null || true
  say "  removed  $dest"
}

apply() {
  if [[ $MODE == uninstall ]]; then remove "${@: -1}"; else "$@"; fi
}

# install_tool <label> <tool-home> <core-dest> <link|generate> <skills-dir>
install_tool() {
  local label=$1 home=$2 core_dest=$3 core_kind=$4 skills_dir=$5 s
  say ""
  if [[ ! -d $home ]]; then
    say "$label — $home not present, skipped"; return
  fi
  say "$label"
  case $core_kind in
    link)     apply link "$CORE" "$core_dest" ;;
    generate) apply generate "$AGENTS/fm/cursor-core.yml" "$CORE" "$core_dest" ;;
  esac
  for s in "${SKILLS[@]}"; do
    apply link "$AGENTS/skills/$s" "$skills_dir/$s"
  done
}

install_git_hooks() {
  local h current
  say ""
  say "Git hooks (all tools that call git commit)"
  if [[ $MODE == uninstall ]]; then
    for h in "${HOOK_SCRIPTS[@]}"; do
      remove "$HOOKS_DEST/$h"
    done
    remove "$HOOKS_DEST/lib/no-ai-attribution.sh"
    current=$(git config --global --get core.hooksPath 2>/dev/null || true)
    if [[ $current == "$HOOKS_DEST" ]]; then
      if [[ $MODE == dry ]]; then
        say "  unset    core.hooksPath"
      else
        git config --global --unset core.hooksPath
        say "  unset    core.hooksPath"
      fi
    elif [[ -n $current ]]; then
      say "  SKIP     core.hooksPath=$current (not owned by this script)"
    else
      say "  absent   core.hooksPath"
    fi
    return
  fi

  for h in "${HOOK_SCRIPTS[@]}"; do
    apply link "$HOOKS/$h" "$HOOKS_DEST/$h"
  done
  apply link "$HOOKS/lib/no-ai-attribution.sh" "$HOOKS_DEST/lib/no-ai-attribution.sh"

  if [[ $MODE == dry ]]; then
    say "  config   core.hooksPath=$HOOKS_DEST"
    return
  fi

  # Make sure linked hooks are executable even if the umask dropped the bit.
  chmod +x "$HOOKS/pre-commit" "$HOOKS/prepare-commit-msg" "$HOOKS/commit-msg"

  current=$(git config --global --get core.hooksPath 2>/dev/null || true)
  if [[ -z $current ]]; then
    git config --global core.hooksPath "$HOOKS_DEST"
    say "  set      core.hooksPath=$HOOKS_DEST"
  elif [[ $current == "$HOOKS_DEST" ]]; then
    say "  ok       core.hooksPath=$HOOKS_DEST"
  else
    say "  CONFLICT core.hooksPath=$current (expected $HOOKS_DEST) — left alone"
    fail=1
  fi
}

# register_claude_hook <add|remove> — PostToolUse entry for lint-on-edit
register_claude_hook() {
  local action=$1 settings="$HOME/.claude/settings.json"
  if [[ $MODE == dry ]]; then
    say "  $action   PostToolUse lint-on-edit in $settings"; return
  fi
  python3 - "$action" "$settings" "$CLAUDE_HOOK_DEST" <<'PY' | while read -r line; do say "  $line"; done
import json, os, sys
action, path, command = sys.argv[1:]
settings = json.load(open(path)) if os.path.exists(path) else {}
entries = settings.setdefault("hooks", {}).setdefault("PostToolUse", [])
mine = [e for e in entries if any(h.get("command") == command for h in e.get("hooks", []))]
if action == "add" and mine:
    print(f"ok       PostToolUse lint-on-edit in {path}"); sys.exit()
if action == "remove" and not mine:
    print(f"absent   PostToolUse lint-on-edit in {path}"); sys.exit()
if action == "add":
    entries.append({"matcher": "Edit|MultiEdit|Write",
                    "hooks": [{"type": "command", "command": command}]})
else:
    entries[:] = [e for e in entries if e not in mine]
    if not entries: del settings["hooks"]["PostToolUse"]
    if not settings["hooks"]: del settings["hooks"]
json.dump(settings, open(path, "w"), indent=2)
open(path, "a").write("\n")
print(f"{'registered' if action == 'add' else 'unregistered'} PostToolUse lint-on-edit in {path}")
PY
}

install_claude_hooks() {
  say ""
  if [[ ! -d $HOME/.claude ]]; then
    say "Claude Code hooks — $HOME/.claude not present, skipped"; return
  fi
  say "Claude Code hooks"
  if [[ $MODE == uninstall ]]; then
    register_claude_hook remove
    remove "$CLAUDE_HOOK_DEST"
    return
  fi
  link "$CLAUDE_HOOKS/lint-on-edit" "$CLAUDE_HOOK_DEST"
  register_claude_hook add
}

say "dotfiles — mode: $MODE"
say "source: $ROOT"

install_tool "Claude Code" "$HOME/.claude" \
  "$HOME/.claude/CLAUDE.md" link "$HOME/.claude/skills"

install_tool "Codex" "$HOME/.codex" \
  "$HOME/.codex/AGENTS.md" link "$HOME/.codex/skills"

install_tool "Cursor" "$HOME/.cursor" \
  "$HOME/.cursor/rules/working-agreements.mdc" generate "$HOME/.cursor/skills-cursor"

say ""
if [[ -d $HOME/.local/bin ]]; then
  say "Commands"
  apply link "$ROOT/bin/new-worktree" "$HOME/.local/bin/new-worktree"
else
  say "Commands — $HOME/.local/bin not present, skipped"
fi

install_git_hooks
install_claude_hooks

say ""
if (( fail )); then
  say "finished with conflicts — resolve the CONFLICT or MISSING lines above"
  exit 1
fi
say "done"

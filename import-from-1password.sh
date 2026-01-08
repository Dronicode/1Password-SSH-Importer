#!/usr/bin/env bash
# import-from-1password.sh
# Fetch SSH private keys from 1Password (CLI or interactive) and install into ~/.ssh

set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
  echo "Do not run this script as root; run as your normal user." >&2
  exit 1
fi

SSH_DIR="$HOME/.ssh"
mkdir -p "$SSH_DIR"
# Default settings
ITEM_NAME=""
OUTFILE=""
FIELD="privateKey"
ADD_TO_AGENT=true

usage(){
  cat <<EOF
Usage: import-from-1password.sh --name ITEM_NAME [--field FIELD] [--file OUTFILE] [--no-add-to-agent]

Examples:
  import-from-1password.sh --name "SSH Personal" --file ~/.ssh/id_ed25519_personal
  import-from-1password.sh --name "SSH Personal"
  import-from-1password.sh --file id_ed25519_personal

Notes:
  - By default the script will add the imported key to your running ssh-agent. To
    skip adding to the agent, pass `--no-add-to-agent`.
  - `--field` selects which field inside the 1Password item to fetch; the default
    is `privateKey`. Use this if your SSH key is stored under a different field name.
  - If `--file` is omitted the script will write the key into `~/.ssh` using a
    filename derived from the item name (spaces -> underscores). If only `--file`
    is provided the script will NOT attempt to fetch from 1Password; it will
    fall back to interactive paste unless you also provide `--name`.
  - If the derived or provided item name does not exist in 1Password the script will
    fall back to an interactive paste prompt where you can paste the private key.

If the 1Password CLI ('op') is available the script will use it; otherwise it will
prompt you to paste the private key text (copy from web UI) and will write it to the
target file.
EOF
}

# Helper: sanitize a proposed basename for filesystem use
sanitize_basename(){
  local s="$1"
  # lowercase, remove characters not in allowed set, convert spaces to underscores
  printf "%s" "$s" | tr '[:upper:]' '[:lower:]' | awk '{gsub(/[^a-z0-9._ -]/, ""); print}' | tr ' ' '_'
}

# Helper: trim leading/trailing blank lines from input but preserve internal blanks
trim_blank_lines(){
  awk '{lines[NR] = $0} END {start=1; for(i=1;i<=NR;i++) if(lines[i]!=""){start=i; break} end=NR; for(j=NR;j>=start;j--) if(lines[j]!=""){end=j; break} for(k=start;k<=end;k++) print lines[k]}'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) ITEM_NAME="$2"; shift 2;;
    --field) FIELD="$2"; shift 2;;
    --file) OUTFILE="$2"; shift 2;;
    --no-add-to-agent) ADD_TO_AGENT=false; shift;;
    -h|--help) usage; exit 0;;
    *) echo "Unknown arg: $1"; usage; exit 2;;
  esac
done

# Validate/derive ITEM_NAME and OUTFILE. Allow either --name or --file (or both).
if [ -z "$ITEM_NAME" ] && [ -z "$OUTFILE" ]; then
  echo "Missing required arg: --name or --file" >&2
  usage
  exit 2
fi

if [ -n "$OUTFILE" ]; then
  BASENAME=$(basename -- "$OUTFILE")
  BASENAME=$(sanitize_basename "$BASENAME")
  OUTFILE="$SSH_DIR/$BASENAME"
  if [ -z "$ITEM_NAME" ]; then
    echo "No --name provided; will not attempt 1Password fetch. Use --name to fetch from 1Password, or paste interactively." >&2
  fi
else
  BASENAME=$(sanitize_basename "$ITEM_NAME")
  OUTFILE="$SSH_DIR/$BASENAME"
  echo "No --file provided; using $OUTFILE" >&2
fi

OUTFILE_FULL=$(realpath --canonicalize-missing "$OUTFILE")
TARGET_DIR=$(dirname "$OUTFILE_FULL")
mkdir -p "$TARGET_DIR"

# If target file exists, prompt for action
if [ -f "$OUTFILE_FULL" ]; then
  printf '%s' "File $OUTFILE_FULL already exists. Overwrite? [y/N]: " >&2
  read -r REPLY
  case "$REPLY" in
    [yY]|[yY][eE][sS])
      ;;
    *)
      echo "Aborting — existing file preserved." >&2
      exit 0
      ;;
  esac
fi

write_key(){
  local content="$1"
  # trim leading/trailing blank lines
  content=$(printf "%s" "$content" | trim_blank_lines)
  # If content is wrapped in a leading/trailing single line containing only
  # a double-quote (some `op` output includes a quoted block), strip those lines.
  # Remove leading/trailing lines that are just a double-quote or placeholder
  # e.g. lines like: "  or [use 'op item get ... --reveal' to reveal]
  content=$(printf "%s\n" "$content" | sed -E '1{/^[[:space:]]*"[[:space:]]*$/d}; $ {/^[[:space:]]*"[[:space:]]*$/d}; 1{/^\[use '"'\''op item get .*--reveal.*\]/d}; $ {/^\[use '"'\''op item get .*--reveal.*\]/d}' 2>/dev/null || printf "%s\n" "$content")

  # Overwrite in-place: remove existing file and write new contents
  if [ -f "$OUTFILE_FULL" ]; then
    rm -f "$OUTFILE_FULL"
  fi
  printf "%s\n" "$content" > "$OUTFILE_FULL"
  chmod 600 "$OUTFILE_FULL"
  echo "Wrote key to $OUTFILE_FULL"

  # basic sanity check: inspect first 5 lines for a private key header
  HEAD5=$(head -n5 "$OUTFILE_FULL" 2>/dev/null || true)
  if ! printf '%s' "$HEAD5" | grep -qE -- '-----BEGIN .*PRIVATE KEY-----'; then
    echo "Error: written file does not contain a recognizable private key header in the first lines." >&2
    echo "First few lines:" >&2
    printf '%s
' "$HEAD5" >&2
    echo "Aborting before attempting to add the key to the agent." >&2
    exit 4
  fi
}

if command -v op >/dev/null 2>&1; then
  echo "1Password CLI detected: preparing to use 'op' to fetch item '$ITEM_NAME' field '$FIELD' (revealed)"
  # Check whether the user is signed in to op. 'op account list' returns 0 when
  # signed in; when not signed in it exits non-zero and may print a hint.
  if ! op account list >/dev/null 2>&1; then
    echo "You appear to be not signed in to 1Password (op)." >&2
    printf '%s' "Do you want to (s)ign in now, or continue with (m)anual paste? [S/m]: " >&2
    read -r CHOICE
    case "$CHOICE" in
      s|S)
        echo "Please sign in now. After signing in, re-run this script." >&2
        exit 5
        ;;
      m|M)
        echo "Proceeding with interactive paste fallback." >&2
        ;;
      *)
        echo "No valid choice selected; proceeding with interactive paste fallback." >&2
        ;;
    esac
  else
    # fetch the field value (request revealed value)
    set +e
    VALUE=$(op item get "$ITEM_NAME" --fields "$FIELD" --reveal 2>/dev/null)
    STATUS=$?
    set -e
    if [ $STATUS -ne 0 ] || [ -z "$VALUE" ]; then
      echo "Failed to fetch revealed value. Verify item name, field, and session. Falling back to interactive paste." >&2
    else
      write_key "$VALUE"
    fi
  fi
fi

# If file not created yet, fallback to interactive paste
if [ ! -f "$OUTFILE_FULL" ]; then
  echo "--- Interactive fallback ---"
  echo "Please open 1Password (web or app), view the private key text for '$ITEM_NAME', copy it, then paste it below." >&2
  echo "End input with an empty line (press Enter on a blank line) or Ctrl-D (EOF)." >&2
  echo "Paste private key now, then press Enter on an empty line to finish:" >&2
  BUF=""
  while true; do
    if ! IFS= read -r LINE; then
      # EOF (Ctrl-D) - finish input
      break
    fi
    # finish on an empty line
    if [ -z "${LINE}" ]; then
      break
    fi
    BUF+="${LINE}"$'\n'
  done
  # If BUF is empty (no data was pasted), abort
  if [ -z "$BUF" ]; then
    echo "No input received. Aborting." >&2
    exit 3
  fi
  write_key "$BUF"
fi

if [ "$ADD_TO_AGENT" = true ]; then
  if [ -z "${SSH_AUTH_SOCK:-}" ]; then
    echo "SSH_AUTH_SOCK not set. Starting a new ssh-agent." >&2
    eval "$(ssh-agent -s)"
  fi
  ssh-add "$OUTFILE_FULL"
  echo "Added $OUTFILE_FULL to ssh-agent. Use 'ssh-add -l' to list keys." >&2
fi

echo "Done. Remember to store a copy of this key in 1Password if you removed it from the web UI." >&2

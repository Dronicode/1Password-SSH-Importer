# SSH Keys and Agents

This note summarizes how SSH private keys, agents, and related tooling work, plus practical commands and troubleshooting steps gathered while building the 1Password importer and configuring multiple GitHub identities.

## Overview

- SSH private keys are used to authenticate clients to remote servers (e.g., `git@github.com`). A keypair is made of a private key (kept secret) and a public key (shared with the server). For GitHub, you add the public key to your account or repo (deploy key).
- `ssh-agent` is an OpenSSH agent that stores unlocked private keys in memory and exposes a socket (`SSH_AUTH_SOCK`) for local processes to request signatures without needing the key passphrase each time.
- Many front-ends and wrappers exist (gpg-agent, keychain, systemd user sockets, 1Password agent). The core mechanism is the agent socket plus environment variables that point clients at it.

## Agent Variants and Options

- `ssh-agent` (OpenSSH): a lightweight process that stores unlocked private keys in memory and exposes a Unix domain socket. Typical usage: `eval "$(ssh-agent)"` then `ssh-add ~/.ssh/id_ed25519`.
- Systemd user socket/service: many distributions provide `ssh-agent.service` and `ssh-agent.socket` as user units. When available, prefer enabling the socket via `systemctl --user enable --now ssh-agent.socket` and exporting `SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"` in shells.
- `gpg-agent`: can provide SSH agent compatibility when configured with `enable-ssh-support`. Useful if you also use `gpg` for signing and want a single agent.
- 3rd-party agents (1Password, Pageant): these may expose or proxy an agent socket. On WSL take care that Windows-provided `ssh.exe`/`ssh-add.exe` do not conflict with the distro-native binaries.

Note: you do not need a private key loaded into an SSH agent to use it. SSH clients can directly read keys from anywhere and use them for authentication. The agent is convenient when your private key is encrypted with a passphrase and you want to unlock it once and cache it to reuse it without re-entering the passphrase. For passwordless (no-passphrase) keys, loading into an agent is optional.

## Environment

- `SSH_AUTH_SOCK` — path to the agent socket (must be exported to shells and programs). Example: `/run/user/1000/ssh-agent.socket` or `~/.ssh/agent-env` sourced file.
- `SSH_AGENT_PID` — process id of the agent (less important with systemd sockets).

## Best Practices

- Prefer systemd user `ssh-agent.socket` when available; it provides a clean lifecycle and a predictable agent socket path.
- The envfile approach (running `ssh-agent` and saving its environment to a file such as `$XDG_RUNTIME_DIR/ssh-agent.env`) is a fallback for environments that do not have a systemd user instance. Do not use the envfile approach if you are using systemd-managed `ssh-agent.socket`.
- Protect private keys with `chmod 600` and restrict `~/.ssh/config` to appropriate permissions.
- Use `AddKeysToAgent yes` in `~/.ssh/config` to add keys to the agent when they are first used; this avoids repeated passphrase prompts for encrypted keys but is unnecessary for keys without passphrases.

## Common commands

### Key creation

```bash
# Create a new ED25519 key pair:
ssh-keygen -t ed25519 -C "you@example.com" -f ~/.ssh/id_ed25519_personal

# Add or change a passphrase for an existing private key:
ssh-keygen -p -f ~/.ssh/id_ed25519_personal

# Recreate a public key from an existing private key (if you lost the `.pub`):
ssh-keygen -y -f ~/.ssh/id_ed25519_personal > ~/.ssh/id_ed25519_personal.pub

# Verify that a private key and public key match (compare fingerprints, they should match):
# fingerprint of public key file
ssh-keygen -lf ~/.ssh/id_ed25519_personal.pub
# fingerprint of the private key (generate pub part on the fly and fingerprint it)
ssh-keygen -lf <(ssh-keygen -y -f ~/.ssh/id_ed25519_personal)
```

### Agent management

- Start an agent in the current shell (one-off):

  - `eval "$(ssh-agent -s)"` — starts an agent and sets `SSH_AUTH_SOCK`/`SSH_AGENT_PID` in your shell.
  - `ssh-agent -t 1h` — run an agent where keys added with `ssh-add` have a default 1 hour lifetime.

- Add and manage keys with `ssh-add`:

  - `ssh-add ~/.ssh/id_ed25519` — prompts for passphrase (if any) and adds the key to the agent.
  - `ssh-add -l` — lists identities currently loaded in the agent (or reports `The agent has no identities.`). If this command errors with "Error connecting to agent", the agent socket is not reachable.
  - `ssh-add -d <key>` — remove a single key; `ssh-add -D` removes all keys from the agent.
  - `ssh-add -t 3600 <key>` — add a key with a 1 hour lifetime (automatically removed after that time).

- Using systemd user units (preferred when available):
  - `systemctl --user enable --now ssh-agent.socket` — enable the socket so systemd will socket-activate the agent on demand.
  - Export socket in shell: `export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"` (see examples below for bash/zsh).

## Troubleshooting

- Diagnosing agent connectivity:

  - `echo "$SSH_AUTH_SOCK"` — prints the path to the agent socket if set.
  - `[ -S "$SSH_AUTH_SOCK" ] && echo "socket OK" || echo "socket missing"` — test whether the socket path exists and is a socket.
  - `ss -xl | grep ssh-agent` — show unix sockets whose name contains `ssh-agent` (may show the path to the socket).
  - `pgrep -u "$USER" -a ssh-agent` — list ssh-agent processes owned by your user; no output means no agent is running.
  - `stat -c '%U %G %a %n' "$SSH_AUTH_SOCK"` — check the socket owner, group and permissions. Expected user owner is you and mode is `srw-------` (socket readable/writable by owner only) on many systems.

- Common failure modes found and resolutions:

  - Windows OpenSSH (`ssh.exe`) being used in WSL

    - Symptom: `ssh-add` or `ssh` fails to connect to the unix-domain socket in WSL because a Windows binary is being invoked.
    - Check if you have shell aliases that point to Windows binaries, such as `ssh = ssh.exe`.
    - Fix: ensure `/usr/bin` is earlier in your `$PATH` in WSL and remove or `unalias` any `ssh`/`ssh-add` aliases.

      ```bash
      export PATH="/usr/bin:$PATH"
      unalias ssh ssh-add 2>/dev/null || true
      ```

  - `XDG_RUNTIME_DIR` unset (agent envfile issues)

    - Symptom: scripts that write `$XDG_RUNTIME_DIR/ssh-agent.env` fail or the envfile is placed in an unexpected location.
    - Fix: set a sensible fallback for `XDG_RUNTIME_DIR` in your shell startup. If you use the envfile approach (only when systemd is not available), a minimal pattern is:

      ```bash
      # Fallback XDG_RUNTIME_DIR and source an envfile if present
      export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      mkdir -p "$XDG_RUNTIME_DIR"
      AGENT_ENV="$XDG_RUNTIME_DIR/ssh-agent.env"
      if [ ! -S "${SSH_AUTH_SOCK:-}" ]; then
        # Start an agent and save its env to AGENT_ENV if no socket is present
        ssh-agent -t 1h > "$AGENT_ENV"
        chmod 600 "$AGENT_ENV"
      fi
      # Source the envfile if available (sets SSH_AUTH_SOCK and SSH_AGENT_PID)
      [ -f "$AGENT_ENV" ] && . "$AGENT_ENV" 2>/dev/null || true
      ```

      Explanation:

      - `export XDG_RUNTIME_DIR=...` provides a default runtime directory when one is not set by the session manager.
      - `mkdir -p` creates it so the envfile can be written there.
      - If no socket is present, start a new `ssh-agent` and write its environment to `AGENT_ENV` so other shells can source it.
      - Sourcing `AGENT_ENV` sets `SSH_AUTH_SOCK` in the current shell so `ssh-add` and `ssh` can talk to the agent.

      Again: prefer systemd `ssh-agent.socket` when available; use this envfile pattern only when you need a fallback for non-systemd environments.

  - Multiple ssh-agent processes and mismatched socket

    - Fix: stop stray agents `pkill -u "$USER" -x ssh-agent` and let systemd manage the socket, or set `SSH_AUTH_SOCK` to the correct socket path.

  - `/proc/<pid>/environ` permission denied when trying to read env of agent
    - Fix: avoid reading other processes' `/proc` env directly; instead use `ss` to discover sockets or export a known socket path.

Additional troubleshooting script:
Raw socket connect test (Python)

```bash
python3 - <<'PY'
import os
import socket

# Use SSH_AUTH_SOCK when available so the test checks the same socket your shell uses
sock_path = os.environ.get('SSH_AUTH_SOCK', '/run/user/1000/ssh-agent.socket')
print('testing socket:', sock_path)
try:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(1.0)
    s.connect(sock_path)
    print('connect OK')
except Exception as e:
    print('connect FAILED:', type(e).__name__, e)
finally:
    try:
        s.close()
    except Exception:
        pass
PY
```

Explanation of the Python test:

- Purpose: verify that a Unix-domain socket exists at the path and that some process is listening. This does not perform any SSH protocol handshake — it only tests socket-level connectivity.
- When to use: run this when `ssh-add` reports "Error connecting to agent" or when `ssh` cannot reach the agent.
- Expected outcomes:
  - `connect OK` — a process is listening at that socket path and the socket is reachable.
  - `connect FAILED: FileNotFoundError [Errno 2]` — socket file does not exist.
  - `connect FAILED: PermissionError [Errno 13]` — you lack permission to open the socket (rare for a user-owned socket).
  - Other errors may indicate the path is not a Unix-domain socket or the runtime environment is misconfigured.

Tips:

- Confirm the path you test matches `echo $SSH_AUTH_SOCK` in the same shell.
- If the Python test fails but `ss -xl` shows the socket path, double-check permissions and that `SSH_AUTH_SOCK` is exported.

## Links and References

- ArchWiki: SSH Keys — https://wiki.archlinux.org/title/SSH_keys
- OpenSSH `ssh`/`ssh-agent` man pages: `man ssh`, `man ssh-agent`, `man ssh-add`

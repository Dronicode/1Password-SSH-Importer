# Git + SSH Integration Notes

This note collects configuration snippets and guidance for using SSH keys with Git. It focuses on two common approaches for selecting which key to use per-repository or per-directory: per-directory Git configs (`includeIf`) and `~/.ssh/config` identity rules.

## Goals

- Keep a portable `~/.gitconfig` that contains global settings and pulls in directory-specific identities via `includeIf`.
- Allow per-directory git settings for `user.name`, `user.email`, `user.signingkey`, and optional `core.sshCommand` to select a specific key when needed.

## SSH vs HTTPS for remotes

Overview

- `ssh` remotes (`git@github.com:owner/repo.git`) use SSH key-based authentication: your local SSH client (and agent) provides a signature to the server. `git` hands off transport to `ssh` (or to whatever command you set with `core.sshCommand`).
- `https` remotes use HTTP(S) transport and generally rely on credential helpers, username/password, or personal access tokens (PATs).

Why SSH is often preferable

- **Agent convenience:** `ssh-agent` lets you unlock a passphrase-protected key once and reuse it for multiple operations without retyping the passphrase.
- **Deterministic identity selection:** with `~/.ssh/config` and `IdentityFile`/`IdentitiesOnly`, you can precisely control which key is offered to which host. This avoids having to embed credentials in Git remotes.
- **No tokens to rotate in remotes:** SSH keys live on disk (and are easily rotated), whereas PATs embedded in scripts or credential stores can be accidentally leaked. SSH keys are generally easier to manage for machine accounts and deploy keys.
- **Automation & deploy keys:** SSH supports dedicated deploy keys for CI or automation without elevating a user's account.
- **Transport control:** `core.sshCommand` and the SSH config provide many transport-level options (timeouts, proxies, jump hosts, strict host key checking) that are harder to express over HTTPS.

When HTTPS may be preferable

- **Network constraints:** some corporate networks or proxies block outbound SSH (port 22) or block non-HTTPS traffic. HTTPS will usually work through standard proxies.
- **User familiarity / tokens:** some users and hosted CI systems already rely on PATs and credential helpers; PATs are sometimes easier to use from scripts if SSH key management is not available.
- **Browser-based authentication / OAuth flows:** some services provide richer browser-driven workflows over HTTPS.

Practical guidance

- Prefer SSH for developer workflows and CI where you control agents and keys. Scope any transport rewrites (e.g., `url.*.insteadOf`) to your development tree to avoid breaking unrelated tools.
- Use `core.sshCommand` in a per-directory Git config or `~/.ssh/config` to deterministically select keys for specific hosts or projects.

## Configuration to use SSH with Git

When you make SSH requests with Git, it needs to know which SSH key to use for authentication against the server. There are two ways to do this: an SSH command in the gitconfig, or settings in the SSH config (recommended).

### Git configuration for ssh

In a global, scoped, or repository gitconfig, the setting `core.sshCommand` can modify the ssh command to include the -i flag with the path to a given auth key. This will trigger when that config is included, so in a repo config it'll only happen for ssh commands within that git repository, while in the global config it will happen for all ssh commands run within any repository.

```ini
[core]
  sshCommand = ssh -i ~/.ssh/id_ed25519_auth_keyname -o IdentitiesOnly=yes
```

This is a simple and convenient approach. Its strength is that it's not scoped to a specific path and will automatically work within any git config wherever it is saved. The weakness is that it only works within existing git repositories and will not authenticate SSH commands from non-Git repositories which may cause some activities to fail such as cloning private repositories. A more robust solution is to configure SSH.

### SSH configuration for git

Below is a standard example for ~/.ssh/config with an explanation below. This is the recommended way to set an auth ssh key for git. The example shows github.com but that can be changed to any remote which authenticates users.

```text
Host github.com
  HostName github.com
  User git
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519_personal
  AddKeysToAgent yes
```

What these options do (brief):

- `Host`: matches the destination host name used by `ssh` (here `github.com`).
- `HostName`: the real host to connect to.
- `User`: login user (for GitHub use `git`).
- `IdentityFile`: path to the private key to try.
- `IdentitiesOnly yes`: restricts the client to the configured identities to avoid offering many agent keys.
- `AddKeysToAgent yes`: when a key is used and unlocked, add it to the agent for reuse.

## Signing Commits with SSH Keys

- OpenSSH supports using SSH keys to sign commits and tags (the `ssh-keygen -Y sign` flow) and Git can be configured to use this mode with `gpg.format = ssh`.
- Signing with SSH keys produces cryptographic signatures attached to commits/tags that can be verified with the corresponding public keys. Verification uses a file of allowed public keys configured by `gpg.ssh.allowedSignersFile` (or equivalent repository-level settings).

When to use SSH signing vs GPG

- Use SSH signing if you prefer OpenSSH tooling and already manage SSH keys centrally (for example, if you keep SSH keys in 1Password and prefer that workflow).
- Use GPG signing when you already have a GPG-based workflow (many projects and distributions expect `gpg` signatures and tooling is mature).
- Both provide strong signatures; choose the one that fits your tooling and verification model.

Best practices for SSH signing

- **Prefer a dedicated signing key:** use a separate key for signing rather than reusing your general-purpose authentication key. That reduces risk if an auth key is exposed or widely distributed (for example, used on many servers or devices).
- **Passphrase-protect the private key:** even signing keys should be protected with a passphrase and stored securely (1Password, hardware tokens if supported).
- **Store public signing keys in the repo/CI:** keep an `allowed_signers` file in the repository (or a canonical path referenced by CI) so verification is reproducible and auditable.
- **Use agent-based unlocks for convenience:** load the signing key into `ssh-agent` (or use a hardware token) so signing is usable without repeatedly entering a passphrase.
- **Rotate and revoke:** when rotating keys, update the `allowed_signers` file and any CI or verification tooling. Remove old public keys from `allowed_signers` to revoke trust.
- **Limit exposure:** do not forward agent sockets or copy signing private keys to machines you do not control. Treat signing keys as higher-value than typical auth keys.

### How to create a signed commit

Git needs this to know which key to use for your signature. Set this by adding `user.signingkey` to the gitconfig, pointing at the keyfile. Also set `gpg.format = ssh` in the config when using an SSH key. To add an SSH key, make sure to point it at the public key file. The actual signing operation will use the corresponding private key.

```ini
[user]
    name = Your Name
    email = you@example.com
    signingkey = ~/.ssh/id_ed25519_signing_keyname.pub

[gpg]
	format = ssh
```

Then when making a commit, add the -S flag to sign it.

```bash
git commit -S -m "Signed change"
```

This is not needed if `commit.gpgsign = true` is in the gitconfig as that forces all commits to be signed.

```ini
[commit]
	gpgsign = true
```

### Verifying Signed Commits

What verification means and why it matters

- Verification is the process of checking that a commit or tag was produced (signed) by a private key that you trust. For SSH-format signing, the verifier checks the cryptographic signature attached to the commit against one or more public keys listed in an `allowed_signers` file.
- Why it's desirable:
  - **Authenticity:** proves that someone holding a trusted private key created the commit.
  - **Integrity:** a valid signature shows the commit object has not been tampered with since signing.
  - **Auditable CI gates:** CI can fail builds if untrusted commits are present, preventing unreviewed or malicious changes from being promoted.
- Provider UI verification (e.g., GitHub/GitLab) is useful human-facing metadata but a repo-local `allowed_signers` allows automated, machine-checkable verification in CI and local workflows.

The `allowed_signers` file:

- Purpose: a machine-readable allow-list of public SSH keys that your repo/CI will accept as valid signers.
- Format: plain text, one SSH public key per line (same format as `~/.ssh/*.pub`).
- Location: set by `gpg.ssh.allowedSigners` in the gitconfig, or for repo-specific, in `.git/allowed_signers`.

Create the allowed signers file. This example shows creating one into a global config, but it can be in the .git dir of a specific repository instead:

```bash
# Copy an existing public key into the repo's allowed_signers
cp ~/.ssh/id_ed25519_signing_keyname.pub ~/.config/git/allowed_signers

# Or combine multiple public keys
cat ~/.ssh/id_ed25519_personal.pub ~/.ssh/id_ed25519_work.pub > ~/.config/git/allowed_signers

# Or export any keys currently loaded into your agent
ssh-add -L > ~/.config/git/allowed_signers
```

Add `gpg.ssh.allowedSignersFile` to the gitconfig with the path to the file.

```ini
[gpg.ssh]
	allowedSignersFile = ~/.config/git/allowed_signers
```

How to verify a signed commit or tag locally:

- Show signature information (human-readable)

```bash
# Show signature for the latest commit
git log --show-signature -1 HEAD

# Show signature for a specific commit or tag
git show --show-signature <commit-ish>
```

- On success you should see confirmation that the signature was created and which public key verified it. Example fragments:
  - `gpg: Signature made ...`
  - `gpg:                using RSA key ...` (or ed25519)
  - `gpg: Good signature from ...`

- If verification fails you'll get non-zero exit codes and messages indicating the signature did not match or that the signer is not in the allowed list.

- Programmatic verification (CI-friendly)

```bash
git verify-commit <commit-ish>
git verify-tag <tag>
# Exit status 0 = success; non-zero = failure
```

### CI recommendations

- Store `.git/allowed_signers` in the repository (or make it available to CI) so the verification step is deterministic:

```bash
git config --local gpg.format ssh
git config --local gpg.ssh.allowedSignersFile .git/allowed_signers
git verify-commit $COMMIT || exit 1
```

- Make the verification step fail the pipeline on non-zero exit codes to prevent untrusted commits from progressing.

## Managing multiple git identities

There may be cases where you need to use multiple git identities, for example personal and work. This can be done by changing the git configs within individual repositories, but if there are many repositories this may be a hassle. A better way is to set up dynamic path based sub-configs.

Instead of adding all settings to `~/.gitconfig` (global), it can contain some generic defaults and conditional `includeIf` blocks to reference sub-configs. Sub-configs such as `.gitconfig-personal` and `.gitconfig-work` are small files that contain project identity and transport overrides. They might live in user home or the directory of the specific project/ repo which they relate to. This can be used to manage separate git identities, making sure the correct ones are used for different projects such as personal and work.

Example `~/.gitconfig` snippet:

```ini
[user]
  name = Your Name
  email = you@example.com

[includeIf "gitdir:~/Development/**"]
  path = ~/.config/git/.gitconfig-personal

[includeIf "gitdir:~/Development/Work/**"]
  path = ~/.config/git/.gitconfig-work
```

What `includeIf "gitdir:..."` does is conditionally include another config file when the repository path matches the pattern; useful for per-workspace overrides.

In this example, it checks the directory `~/Development/**`. If the working dir matches this or is a subdir, then it will include the config at `~/.config/git/.gitconfig-personal`. Whether this fails or succeeds, it then tries again at the following includeIf block.

Include behavior & ordering

- To include another config unconditionally (so it behaves like a general/global fragment), add an `[include]` block in `~/.gitconfig`
- Use `includeIf` to include the target file when the condition matches (for example `gitdir:~/Development/Work/**`).
- Order matters: Git reads your configuration files and applies settings in order. When multiple values for the same key are encountered, the last one wins. Put general settings first and more-specific includes later so they can override broader defaults. If you set `user.name` in `~/.gitconfig` and later include a work-specific config (via `includeIf`) that also sets `user.name`, the work-specific value will override the global one for repositories matching the `includeIf` condition.

Within the sub-configs, you can include the git configuration settings you want applied to all the repositories within this dir. This example below is fully configured for commit signing too. Notice that this means you can also set up different signatures according to the project directory.

```ini
[user]
  name = Your Name
  email = you@example.com
  signingkey = ~/.ssh/id_ed25519_signing_keyname.pub

[commit]
  gpgsign = true

[gpg]
  format = ssh

[gpg.ssh]
  allowedSignersFile = ~/.config/git/allowed_signers

[url "git@github.com:"]
  insteadOf = https://github.com/

[url "git@gitlab.com:"]
  insteadOf = https://gitlab.com/
```

Common per-directory keys and what they do (put these in `~/.gitconfig-personal` or `~/.gitconfig-work`):

- `user.name` / `user.email`: the author/committer identity for commits in repositories that include this file. Only needed if it is different from what is in the global config.
- `user.signingkey`: the key used for signing commits (could be an SSH signing key or a GPG key identifier depending on your signing setup).
- `commit.gpgsign = true`: sign commits by default. This is equivalent to always passing `-S` to `git commit`.
- `gpg.format = ssh`: tells Git that you sign commits using OpenSSH/SSH keys (rather than traditional GPG keys). Only set this if you specifically use SSH-format signing.
- `gpg.ssh.allowedSignersFile`: optional key for when using SSH-based commit signing, this points to a file that lists allowed SSH public keys for local verification of those signatures.
- `core.sshCommand`: optionally force the `ssh` invocation for Git commands in this context (useful for GUI tools or when `Match exec` in `~/.ssh/config` is insufficient).
- `url.<ssh>:insteadOf`: change HTTPS remotes to SSH automatically.

Warning: `url.*.insteadOf` rewrites should not be global

- `url.<base>.insteadOf` rewrites change how Git interprets remote URLs globally. If placed in a globally-included config, they will affect every Git operation the user runs. This is often the root cause when installers or external scripts fail because Git resolves a URL to a different transport (e.g., `https://...` rewritten to `git@...`).
- Keep `url.*.insteadOf` scoped with `includeIf` (for example `gitdir:~/Development/**`) so the rewrite is only active when you are working within your development tree and expecting your SSH identity to be used.

## Authenticating with multiple SSH identities

To authenticate with multiple SSH keys for different git identities, `Match exec` can add conditional blocks to the ssh config. There are two common approaches, both will be included below because they do not conflict and they each provide different strengths:

1. Path-based `Match exec` — choose a key when the current working directory is under a specific path (`/home/<user>/Development/Work/`). This works for shells and CLI tools run from those directories and is handy when you consistently organize projects by folder. This works a lot like includeIf in the gitconfigs.

2. Email-based `Match exec` — choose a key when `git config user.email` matches a known address. This is useful when your per-repo git config already sets the correct email and you want ssh to follow that identity. This has the same strength and weakness as the `core.sshCommand` option for gitconfigs, but is a much better alternative because it can still be conditional.

Examples:

```text
# Path-based: any PWD under Development/Work uses the work identity
Match host github.com exec "sh -c 'pwd | grep -q "^~/Development/Work"'"
  IdentityFile ~/.ssh/id_ed25519_work_auth

# Email-based: if git user.email is your work address, use the work identity
Match host github.com exec "[ $(git config user.email) = user@email.com ]"
  IdentityFile ~/.ssh/id_ed25519_work_auth
```

Why include both?

- Path matching makes `ssh` use the correct key when you `git clone` into an empty directory under your Work tree.
- Email matching makes `ssh` pick the expected identity when you're inside a repo whose git config already specifies the email.
  Both approaches are complementary and can be included together because they address slightly different cases and will not conflict.

Notes and caveats

- `Match exec` runs a shell command in the SSH client; be careful to make the command POSIX-safe and robust against wrappers or alias output (call `/usr/bin/git` if your `git` is wrapped).
- GUI tools may spawn `ssh` from a different working directory or environment and may not trigger path-based `Match exec` — `core.sshCommand` can be used in per-repo configs as a deterministic fallback.

## Useful Commands

- Show which SSH command Git will use (per repo):
  - `git config --show-origin core.sshCommand` or `git config --get core.sshCommand`.

- Test SSH auth to GitHub (simple):
  - `ssh -T git@github.com`

- Test SSH auth with verbosity (shows which keys are offered and which is accepted):
  - `ssh -vT git@github.com` # single `-v` for useful detail
  - `ssh -vvvT git@github.com` # very verbose, shows packet-level details
  - Explanation: look for lines like `Offering public key: ...` and `Authenticated to github.com`.

- Force a specific identity for a single Git command (one-off):
  - `GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_work -o IdentitiesOnly=yes' git push`

- Force a specific identity for all Git commands in the current shell session:
  - `export GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_work -o IdentitiesOnly=yes'`
  - Then run any `git` command (push/pull/fetch).

## Troubleshooting

- If `ssh -T git@github.com` fails but `ssh -i <key>` works, check `~/.ssh/config` for `IdentitiesOnly` and `IdentityFile` rules and check that `SSH_AUTH_SOCK` points at the agent that has the key loaded.
- If VS Code git operations fail, restart the VS Code Remote/Server process so it inherits `SSH_AUTH_SOCK` from your login session.
- Check `ssh -vT git@github.com` and inspect `ssh -v` output to see which identities are being offered and which was accepted.
  For general SSH testing and detailed agent/key troubleshooting, see [[ssh-keys-and-agents]].

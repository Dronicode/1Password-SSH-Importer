## Purpose

Small helper to import SSH private keys from 1Password into ~/.ssh and (optionally) add them to the ssh-agent.

I wasn't able to download my ssh keys from 1pass so I made this script. Then 5 minutes later I realised actually you can export the keys from 1pass but this script is still useful because the interactive mode is a nice easy way to transfer existing ssh keys to a remote server through the terminal without installing op cli there.

## Usage

Example:

```bash
mkdir -p ~/bin
# copy the script to ~/bin/import-from-1password.sh and make executable
~/bin/import-from-1password.sh --name "SSH Personal" --file ~/.ssh/id_ed25519_personal --add-to-agent
```

## Notes

- If the 1Password CLI (`op`) is installed and signed in the script will attempt to fetch the item.
- If `op` is not available the script falls back to a paste/copy interactive mode.
- Keys are written with `chmod 600`.

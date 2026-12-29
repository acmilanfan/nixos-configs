# tg2kobo

Forward selected Telegram messages to a private inbox chat, run one
command, and the new messages land on your Kobo as an EPUB.

## How it works

1. Create a private Telegram group or channel (e.g. **Kobo Inbox**) —
   this is your reading queue.
2. Forward any message you want to read into it.
3. Run `tg2kobo`. It pulls everything newer than the last export and
   builds one EPUB per message (titled from the message text; forwarded
   messages keep the ORIGINAL message's date and author). Each book is
   copied to a mounted Kobo. If the Kobo is not attached, the EPUBs are
   queued and copied automatically on the next successful run after
   you plug in.

## Setup (once)

```bash
# 1. API credentials: https://my.telegram.org/apps → API development tools
export TG_API_ID=12345
export TG_API_HASH=deadbeef...

# 2. Interactive login (phone + code, supports 2FA); session is saved:
tg2kobo -login
```

Credentials are only read from the environment; the session file
defaults to `~/.local/share/tg2kobo/session.json` — store both however
you like (`pass`, shell profile, direnv).

## Usage

```bash
tg2kobo                 # export + copy if Kobo mounted, else queue
tg2kobo -no-copy        # build EPUBs into the out dir only; they stay queued for the next run
tg2kobo -inbox "My Q" -out ~/my-q  # separate directory for another inbox
tg2kobo -out ~/books    # custom output/state dir
```

The inbox title defaults to `Kobo Inbox` (override with `TG2KOBO_INBOX`).
Use one output directory per inbox. The saved cursor belongs to the
resolved Telegram chat or channel ID, so a title change is fine. If another
export holds the directory lock, wait for it to finish and retry. Leave
`.state.lock` in place; the lock releases when the process exits.

Kobo mount detection scans `/Volumes/*` on macOS and
`/run/media/*` + `/media/*` on Linux for a directory containing
"kobo" (case-insensitive).

The queue in `.state.json` records filenames relative to `-out`. Keep the
EPUBs with that file. If a book goes missing or cannot be read, restore it
under its original name and rerun. A failed transfer stays queued. The
exporter stages a replacement on the Kobo before renaming it over an
existing book, so a retry needs room for a second copy.

## Upgrading an existing output directory

Older state files have no inbox ID. Run your usual command. If there is a
saved cursor or queue, the exporter stops and shows the resolved ID before
using that state. **Verify that this is the original inbox** and that its
queued books are in `-out`. Then repeat the command once with the exact
`-adopt-legacy` value shown, for example:

```bash
tg2kobo -inbox "Kobo Inbox" -out ~/books -adopt-legacy channel:12345
```

This keeps the cursor and converts old absolute or relative paths to
filenames in `-out`. Omit the flag on later runs. If unsure, choose a
fresh `-out` to export from the beginning and leave the old state intact.
Avoid running an older binary against the upgraded directory.

## Development

```bash
go test ./...   # unit tests for state, rendering, epub, mounts
nix build       # see nixos/common/pkgs/tg2kobo.nix (exposed via overlays as pkgs.tg2kobo)
```

Layout follows the repo convention: source in `apps/tg2kobo`,
packaging in `nixos/common/pkgs/`.

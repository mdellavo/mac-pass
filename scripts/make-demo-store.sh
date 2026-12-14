#!/usr/bin/env bash
# Creates a demo GnuPG home and password store full of fake entries, for screenshots.
# Nothing here is real: the key has no passphrase and every password is made up.
#
# Usage: scripts/make-demo-store.sh <dir>
#   <dir>/gnupg   GNUPGHOME with the key "Demo User <demo@example.com>"
#   <dir>/store   PASSWORD_STORE_DIR, a git repository with a short history
#
# Keep <dir> short (gpg-agent's socket path is limited to about 100 bytes).
set -euo pipefail

DIR="${1:?usage: scripts/make-demo-store.sh <dir>}"
rm -rf "$DIR"
mkdir -p "$DIR/gnupg"
chmod 700 "$DIR/gnupg"
DIR="$(cd "$DIR" && pwd)"

export GNUPGHOME="$DIR/gnupg"
export PASSWORD_STORE_DIR="$DIR/store"
export GIT_AUTHOR_NAME="Demo User" GIT_AUTHOR_EMAIL="demo@example.com"
export GIT_COMMITTER_NAME="Demo User" GIT_COMMITTER_EMAIL="demo@example.com"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

echo "pinentry-program $(command -v pinentry-mac || echo /opt/homebrew/bin/pinentry-mac)" > "$GNUPGHOME/gpg-agent.conf"
gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
  --quick-gen-key "Demo User <demo@example.com>" default default never
FPR="$(gpg --list-secret-keys --with-colons | awk -F: '/^fpr:/ {print $10; exit}')"

pass init "$FPR" >/dev/null
pass git init >/dev/null
git -C "$PASSWORD_STORE_DIR" branch -m main
# Repository-local identity, so commits made by the app don't depend on your global git config.
git -C "$PASSWORD_STORE_DIR" config user.name "Demo User"
git -C "$PASSWORD_STORE_DIR" config user.email "demo@example.com"
git -C "$PASSWORD_STORE_DIR" config commit.gpgsign false

add() { # add <path> <content>
  printf '%s\n' "$2" | pass insert --multiline --force "$1" >/dev/null
}
at() { # at <date>: commit date for the following pass commands
  export GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1"
}
# Expiry dates relative to today, so the demo always has one expired and one expiring soon.
EXPIRED="$(date -v-12d +%F)"
SOON="$(date -v+9d +%F)"
LATER="$(date -v+8m +%Y-%m)"

# Work/github has a history: created as Code/github, renamed, then its password changed.
at "$(date -v-14m '+%Y-%m-%dT10:12:00')"
add "Code/github" "old-Pa55word!
username: alex-dev
url: github.com"
at "$(date -v-7m '+%Y-%m-%dT16:40:00')"
pass mv Code/github Work/github >/dev/null
at "$(date -v-3d '+%Y-%m-%dT09:05:00')"
add "Work/github" "gH7!qLm2-vXr9#Tz
username: alex-dev
url: https://github.com/login
tags: work, code
expires: $LATER
otpauth://totp/GitHub:alex-dev?secret=JBSWY3DPEHPK3PXP&issuer=GitHub

Recovery codes are printed and kept in the office safe."
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
add "Work/gitlab" "Kp4\$wN8zR!m2Qe
username: alex.devlin
url: https://gitlab.example.com
tags: work, code"
add "Work/aws-console" "aW5%nQ2!pL7rZx
username: alex.devlin
account id: 123456789012
url: https://console.aws.amazon.com
access key id: AKIAEXAMPLEDEMO42
secret access key: wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
tags: work, cloud
expires: $SOON"
add "Work/vpn" "corp-VPN-2026!
username: adevlin
server: vpn.example.com"
add "Email/fastmail" "Fm9#xR2!kQ7wLp
email: alex@example.com
url: https://app.fastmail.com
otpauth://totp/Fastmail:alex@example.com?secret=KRSXG5CTMVRXEZLU&issuer=Fastmail"
add "Email/gmail" "Gm-4kT!9zRw2xQ
email: alex.devlin@gmail.example
url: https://mail.google.com"
add "Finance/acme-bank" "Ab8!vK3#nQ2pLz
username: alexdevlin
url: https://bank.example.com
pin: 4821
security answer: Blue Heron
card number: 4000 1234 5678 9010
phone: +1 (555) 010-0142
street address: 200 Market Street, Springfield
tags: finance

Branch: Main Street, account ending 4417."
add "Finance/brokerage" "Br0k3r-Q7!xZ2m
username: alex.devlin
url: https://invest.example.com
tags: finance
expires: $EXPIRED

Password rotation is required every 90 days."
add "Shopping/amazon" "Az9#mQ2!xR7kLw
email: alex@example.com
url: https://www.amazon.com"
add "Shopping/etsy" "Et5y!kQ2#mZ8xP
email: alex@example.com
url: https://www.etsy.com"
add "Social/mastodon" "M4st0d0n!zQ7xR
username: @alex@hachyderm.example
url: https://hachyderm.example"
add "Social/bluesky" "Bsky-8!qZ2xR4m
username: alexdev.bsky.social
url: https://bsky.app"
add "Social/reddit" "Rd9!xQ2#kZ7mLp
username: alex_dev
url: https://www.reddit.com"
add "Home/wifi" "correct horse battery staple
ssid: Devlin-Home-5G
security: WPA3"
add "Home/router" "R0ut3r!Adm1n#9
username: admin
url: http://192.168.1.1"
add "Services/GoogleCloud" "Gc7!kQ2#xZ9mRw
email: alex@example.com
url: https://console.cloud.google.com
tags: cloud
otpauth://totp/Google:alex@example.com?secret=MFRGGZDFMZTWQ2LK&issuer=Google"
add "Services/cloudflare" "Cf8#xQ2!mZ7kRp
email: alex@example.com
url: https://dash.cloudflare.com
tags: cloud"
add "Gaming/steam" "St3am!Q7xZ2#kM
username: alexplays
url: https://store.steampowered.com
otpauth://totp/Steam:alexplays?secret=GEZDGNBVGY3TQOJQ&issuer=Steam"

# For the health report: a reused password, and an old, weak printer login on plain http.
add "Shopping/ebay" "Rd9!xQ2#kZ7mLp
email: alex@example.com
url: https://www.ebay.com"
at "$(date -v-26m '+%Y-%m-%dT11:20:00')"
add "Home/printer" "admin123
username: admin
url: http://printer.example.com"
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE

# A deleted entry, for Recently Deleted.
at "$(date -v-40d '+%Y-%m-%dT09:30:00')"
add "Shopping/old-forum" "Forum-Old-2019!
username: alex_dev
url: https://forum.example.com"
at "$(date -v-2d '+%Y-%m-%dT18:45:00')"
pass rm --force "Shopping/old-forum" >/dev/null
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE

# A binary entry: a made-up QR-style image, stored the way `pass insert -m < file` does.
python3 - "$DIR/backup-qr.png" <<'PY'
import random, struct, sys, zlib
random.seed(7)
n, scale, quiet = 29, 10, 4
grid = [[random.random() < 0.45 for _ in range(n)] for _ in range(n)]
def finder(r0, c0):
    for r in range(7):
        for c in range(7):
            edge = r in (0, 6) or c in (0, 6)
            core = 2 <= r <= 4 and 2 <= c <= 4
            grid[r0 + r][c0 + c] = edge or core
for r0, c0 in ((0, 0), (0, n - 7), (n - 7, 0)):
    finder(r0, c0)
size = (n + 2 * quiet) * scale
rows = []
for y in range(size):
    row = bytearray([0])
    for x in range(size):
        r, c = y // scale - quiet, x // scale - quiet
        dark = 0 <= r < n and 0 <= c < n and grid[r][c]
        row += bytes([0x1d, 0x1f, 0x2a]) if dark else bytes([0xff, 0xff, 0xff])
    rows.append(bytes(row))
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
pass insert --multiline --force "Documents/backup-codes-qr" < "$DIR/backup-qr.png" >/dev/null
rm "$DIR/backup-qr.png"

# A local "remote" with everything pushed, then one commit not pushed and one change not
# committed, so the tree shows its git marks.
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
git init --quiet --bare "$DIR/remote.git"
git -C "$PASSWORD_STORE_DIR" remote add origin "$DIR/remote.git"
git -C "$PASSWORD_STORE_DIR" push --quiet -u origin main
add "Social/mastodon" "Pl@net-Tusk-2041
username: alex@example.social
url: https://example.social"
printf '%s\n' "Wq9!fjord-Lantern-77
username: alex
url: https://vpn.example.com" | gpg --batch --quiet --yes --encrypt --recipient "$FPR" \
  --output "$PASSWORD_STORE_DIR/Work/vpn.gpg"

echo "Demo store ready:"
echo "  GNUPGHOME=$GNUPGHOME"
echo "  PASSWORD_STORE_DIR=$PASSWORD_STORE_DIR"
echo "  $(find "$PASSWORD_STORE_DIR" -name '*.gpg' | wc -l | tr -d ' ') entries"

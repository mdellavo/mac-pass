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

add() { # add <path> <content>
  printf '%s\n' "$2" | pass insert --multiline --force "$1" >/dev/null
}

add "Work/github" "gH7!qLm2-vXr9#Tz
username: alex-dev
url: https://github.com/login
otpauth://totp/GitHub:alex-dev?secret=JBSWY3DPEHPK3PXP&issuer=GitHub

Recovery codes are printed and kept in the office safe."
add "Work/gitlab" "Kp4\$wN8zR!m2Qe
username: alex.devlin
url: https://gitlab.example.com"
add "Work/aws-console" "aW5%nQ2!pL7rZx
username: alex.devlin
account id: 123456789012
url: https://console.aws.amazon.com
access key id: AKIAEXAMPLEDEMO42
secret access key: wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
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

Branch: Main Street, account ending 4417."
add "Finance/brokerage" "Br0k3r-Q7!xZ2m
username: alex.devlin
url: https://invest.example.com"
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
otpauth://totp/Google:alex@example.com?secret=MFRGGZDFMZTWQ2LK&issuer=Google"
add "Services/cloudflare" "Cf8#xQ2!mZ7kRp
email: alex@example.com
url: https://dash.cloudflare.com"
add "Gaming/steam" "St3am!Q7xZ2#kM
username: alexplays
url: https://store.steampowered.com
otpauth://totp/Steam:alexplays?secret=GEZDGNBVGY3TQOJQ&issuer=Steam"

echo "Demo store ready:"
echo "  GNUPGHOME=$GNUPGHOME"
echo "  PASSWORD_STORE_DIR=$PASSWORD_STORE_DIR"
echo "  $(find "$PASSWORD_STORE_DIR" -name '*.gpg' | wc -l | tr -d ' ') entries"

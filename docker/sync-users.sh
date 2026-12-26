#!/bin/sh
# Save CloudPanel-created system accounts (uid/gid >= 1000) in /data so site
# and SSH users survive a container recreate.
set -e
STATE=/data/state/etc
mkdir -p "$STATE"
awk -F: '$3 >= 1000 && $3 < 60000' /etc/passwd > "$STATE/passwd.tmp"
awk -F: '$3 >= 1000 && $3 < 60000' /etc/group > "$STATE/group.tmp"
awk -F: 'NR==FNR { u[$1]=1; next } ($1 in u)' "$STATE/passwd.tmp" /etc/shadow > "$STATE/shadow.tmp" 2>/dev/null || : > "$STATE/shadow.tmp"
awk -F: 'NR==FNR { g[$1]=1; next } ($1 in g)' "$STATE/group.tmp" /etc/gshadow > "$STATE/gshadow.tmp" 2>/dev/null || : > "$STATE/gshadow.tmp"
for f in passwd group shadow gshadow; do
  mv "$STATE/$f.tmp" "$STATE/$f"
done

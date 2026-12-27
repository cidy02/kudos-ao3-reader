#!/bin/sh
# Makes AO3 unreachable from a hosted runner before anything of Kudos runs there
# (docs/AO3_NETWORKING_POLICY.md: automation never contacts AO3). Its names point at the
# runner itself: nothing listens there, so a stray request fails at once, unless the made-up
# AO3 of the integration tests has been started on it (Scripts/ci/fake-ao3).
#
# Fails when a name still resolves anywhere else, so a job never goes on unprotected.
# With --check it changes nothing and only looks.
set -eu

NAMES="archiveofourown.org www.archiveofourown.org download.archiveofourown.org \
media.archiveofourown.org static.archiveofourown.org status.archiveofourown.org \
insecure.archiveofourown.org test.archiveofourown.org archiveofourown.com www.archiveofourown.com \
archiveofourown.net www.archiveofourown.net archiveofourown.gay ao3.org www.ao3.org \
transformativeworks.org www.transformativeworks.org"

if [ "${1:-}" != --check ]; then
  if [ -z "${CI:-}" ]; then
    echo "block-ao3: this changes /etc/hosts, so it only runs on a CI runner." >&2
    exit 64
  fi

  {
    echo "# Kudos CI: AO3 is never contacted from a runner"
    for name in $NAMES; do
      echo "127.0.0.1 $name"
      echo "::1 $name"
    done
  } | sudo tee -a /etc/hosts > /dev/null

  if command -v dscacheutil > /dev/null 2>&1; then
    sudo dscacheutil -flushcache
    sudo killall -HUP mDNSResponder 2> /dev/null || true
  fi
fi

for name in $NAMES; do
  addresses="$(python3 -c '
import socket, sys
print("\n".join(sorted({a[4][0] for a in socket.getaddrinfo(sys.argv[1], 443)})))' "$name")"
  for address in $addresses; do
    case "$address" in
      127.0.0.1 | ::1) ;;
      *) echo "block-ao3: $name still resolves to $address" >&2; exit 1 ;;
    esac
  done
done
echo "block-ao3: AO3's names point at this runner"
unused=1

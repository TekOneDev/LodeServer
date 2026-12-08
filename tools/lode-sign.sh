#!/usr/bin/env bash
# Signs the given files, and every unsigned .exe, .dll, .ps1 and .psm1 in the given folders, with TekOne's Azure Artifact
# Signing certificate, through jsign. Files that already carry a signature (Microsoft's runtime, signed packages)
# are left alone, so they never get a second signature.
#   tools/lode-sign.sh <file-or-folder>...
# Settings (environment):
#   AZURE_ACCESS_TOKEN  token for https://codesigning.azure.net (the release workflow gets it by GitHub OIDC)
#   SIGN_ENDPOINT       default jpe.codesigning.azure.net (account "tekone" is in Japan East)
#   SIGN_ACCOUNT        default tekone
#   SIGN_PROFILE        the Public Trust certificate profile (repo variable)
#   JSIGN_JAR           path to jsign-7.6.jar (else "jsign" on PATH)
#   SIGN_REQUIRED=1     fail instead of leaving the build unsigned
# Same script in LodeDesktop, LodeServer and LodeWebsite (tools/lode-sign.sh): change all three together.
set -euo pipefail
SIGN_ENDPOINT=${SIGN_ENDPOINT:-jpe.codesigning.azure.net}
SIGN_ACCOUNT=${SIGN_ACCOUNT:-tekone}
if [ -z "${AZURE_ACCESS_TOKEN:-}" ] || [ -z "${SIGN_PROFILE:-}" ]; then
  if [ "${SIGN_REQUIRED:-0}" = "1" ]; then echo "Signing is required but AZURE_ACCESS_TOKEN or SIGN_PROFILE is not set." >&2; exit 1; fi
  echo "NOT SIGNED: no signing settings (only the release workflow on GitHub signs)."; exit 0
fi
if [ -n "${JSIGN_JAR:-}" ]; then JSIGN=(java -jar "$JSIGN_JAR"); elif command -v jsign >/dev/null; then JSIGN=(jsign); else
  echo "jsign not found (set JSIGN_JAR)." >&2; exit 1; fi

# True if a PE file has an Authenticode signature (security directory present), or a script has a signature block.
signed() {
  case "${1,,}" in
    *.ps1|*.psm1) grep -q '^# SIG # Begin signature block' "$1" ;;
    *) python3 -I - "$1" <<'PY'
import struct, sys
with open(sys.argv[1], 'rb') as f: d = f.read(4096)
if d[:2] != b'MZ': sys.exit(1)
pe = struct.unpack_from('<I', d, 0x3c)[0]
magic = struct.unpack_from('<H', d, pe + 24)[0]
dirs = pe + 24 + (96 if magic == 0x10b else 112)
size = struct.unpack_from('<I', d, dirs + 4 * 8 + 4)[0]   # data directory 4 = certificate table
sys.exit(0 if size > 0 else 1)
PY
    ;;
  esac
}

LIST=$(mktemp); trap 'rm -f "$LIST"' EXIT
n=0; skipped=0
while IFS= read -r -d '' f; do
  if signed "$f"; then skipped=$((skipped+1)); else printf '%s\n' "$f" >> "$LIST"; n=$((n+1)); fi
done < <(for a in "$@"; do
  # A file named directly is signed whatever its name (NSIS hands over its uninstaller as a temp file); folders
  # are searched for programs and scripts.
  if [ -f "$a" ]; then printf '%s\0' "$a"
  else find "$a" -type f \( -iname '*.exe' -o -iname '*.dll' -o -iname '*.ps1' -o -iname '*.psm1' \) -print0; fi
done)
echo "Signing $n file(s); $skipped already signed by their publisher."
[ "$n" -eq 0 ] && exit 0
# One jsign run for the whole list; the timestamp keeps signatures valid after the certificate expires.
"${JSIGN[@]}" --storetype TRUSTEDSIGNING --keystore "$SIGN_ENDPOINT" --storepass "$AZURE_ACCESS_TOKEN" \
  --alias "$SIGN_ACCOUNT/$SIGN_PROFILE" --tsaurl http://timestamp.acs.microsoft.com --tsmode RFC3161 \
  --replace "@$LIST"
while IFS= read -r f; do signed "$f" || { echo "Still unsigned after signing: $f" >&2; exit 1; }; done < "$LIST"
echo "Signed $n file(s) with $SIGN_ACCOUNT/$SIGN_PROFILE."

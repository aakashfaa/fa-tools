#!/usr/bin/env bash
#
# Figure out which App Store Connect API key in ~/.appstoreconnect/private_keys/
# belongs to the Finegold Alexander team and can see the FA Tools app.
#
#   ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx ./ios/scripts/which-asc-key.sh
#
# The issuer ID is NOT a secret and is not per-key: it's one value for the whole
# team, printed at the top of App Store Connect -> Users and Access ->
# Integrations -> App Store Connect API, right above the key list.

set -uo pipefail

: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID first (see the header of this script)}"

KEY_DIR="$HOME/.appstoreconnect/private_keys"
shopt -s nullglob
KEYS=("$KEY_DIR"/AuthKey_*.p8)
[[ ${#KEYS[@]} -gt 0 ]] || { echo "!! no AuthKey_*.p8 in $KEY_DIR"; exit 1; }

for path in "${KEYS[@]}"; do
	id="$(basename "$path")"; id="${id#AuthKey_}"; id="${id%.p8}"
	echo "==> Trying key $id"
	out="$(xcrun altool --list-apps --apiKey "$id" --apiIssuer "$ASC_ISSUER_ID" --output-format json 2>&1)"
	if grep -q "FA Tools\|com.faainc.FA-Tools" <<<"$out"; then
		echo "    ✅ authenticates AND can see FA Tools — use this one:"
		echo "       export ASC_KEY_ID=$id"
		echo "       export ASC_ISSUER_ID=$ASC_ISSUER_ID"
	elif grep -qi "unauthorized\|not authorized\|401\|invalid\|forbidden" <<<"$out"; then
		echo "    ❌ rejected (wrong team, revoked, or issuer mismatch)"
	else
		echo "    ⚠️  authenticated but FA Tools not in its app list — insufficient role, or wrong team"
	fi
	echo "$out" | head -c 400 | sed 's/^/       /'
	echo
done

#!/usr/bin/env bash
set +x
set -euo pipefail

key_file="${1:-$HOME/vault-init.json}"
vault=(kubectl --request-timeout=15s -n vault exec vault-0 -- vault)

exit_code=0
status=$("${vault[@]}" status -format=json) || exit_code=$?
if [[ "$exit_code" != 0 && "$exit_code" != 2 ]]; then
  exit "$exit_code"
fi

if ! jq -e '.initialized and .type == "shamir" and .t == 1' <<<"$status" >/dev/null; then
  echo 'Expected an initialized Vault with a Shamir threshold of 1.' >&2
  exit 1
fi

if jq -e '.sealed == false' <<<"$status" >/dev/null; then
  echo 'Vault is already unsealed.'
  exit 0
fi

jq -er '.unseal_keys_b64[0] | strings | select(length > 0)' "$key_file" |
  tr -d '\n' |
  kubectl --request-timeout=15s -n vault exec -i vault-0 -- \
    vault write -format=json sys/unseal key=- >/dev/null

"${vault[@]}" status -format=json | jq -e '.sealed == false' >/dev/null
echo 'Vault unsealed.'

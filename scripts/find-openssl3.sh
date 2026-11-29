#!/bin/bash
# Print the OpenSSL 3 executable used by the Ed25519 setup and release scripts.
for binary in "${WINMACKEY_OPENSSL:-}" "$HOME/.local/share/winmackey/openssl/bin/openssl" \
              "/opt/homebrew/opt/openssl@3/bin/openssl" "/usr/local/opt/openssl@3/bin/openssl" \
              "$(command -v openssl)" "/opt/homebrew/bin/openssl" "/usr/local/bin/openssl"; do
    if [[ -x "$binary" && "$("$binary" version 2>/dev/null)" == "OpenSSL 3."* ]]; then
        printf '%s\n' "$binary"
        exit 0
    fi
done
echo 'OpenSSL 3 is required. Install openssl@3 or set WINMACKEY_OPENSSL to its executable.' >&2
exit 1

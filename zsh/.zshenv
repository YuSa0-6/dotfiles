. "$HOME/.cargo/env"

# Cloudflare WARP re-signs TLS with its Gateway CA; Node/Bun tools (pi etc.) ignore the macOS keychain, so trust WARP's copy of the CA.
warp_ca="/Library/Application Support/Cloudflare/installed_cert.pem"
[[ -r $warp_ca ]] && export NODE_EXTRA_CA_CERTS=$warp_ca
unset warp_ca

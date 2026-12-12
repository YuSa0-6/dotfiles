. "$HOME/.cargo/env"

# Cloudflare WARP re-signs TLS with its Gateway CA; Node/Bun tools (pi etc.) ignore the macOS keychain, so trust WARP's copy of the CA.
warp_ca="/Library/Application Support/Cloudflare/installed_cert.pem"
[[ -r $warp_ca ]] && export NODE_EXTRA_CA_CERTS=$warp_ca
unset warp_ca

#AWSume alias to source the AWSume script
alias awsume="source \$(pyenv which awsume)"

#Auto-Complete function for AWSume
#Auto-Complete function for AWSume
fpath=(~/.awsume/zsh-autocomplete/ $fpath)

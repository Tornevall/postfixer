#!/usr/bin/env bash
# Shared SpamAssassin setup for installation, apply and migration.

configure_spamassassin_network_checks() (
    local config_dir="${POSTFIXER_SPAMASSASSIN_CONFIG_DIR:-/etc/spamassassin}"
    local state_dir="${POSTFIXER_SPAMASSASSIN_STATE_DIR:-/var/lib/spamassassin}"
    local temporary file

    # Create helper state as the same user that runs spamc and its checks.
    # Preserve existing Razor settings, identities and Pyzor server lists.
    cd /
    runuser -u debian-spamd -- bash -eu -c '
        umask 077
        mkdir -p -- "$1/.razor" "$1/.pyzor"
        chmod 0700 -- "$1/.razor" "$1/.pyzor"
        config="$1/.razor/razor-agent.conf"
        if [[ ! -e "$config" ]]; then
            set -o noclobber
            printf "razorhome = %s/.razor\n" "$1" > "$config"
        fi
        test -r "$config"
    ' bash "$state_dir" || die "Cannot prepare Razor and Pyzor state for debian-spamd in ${state_dir}."

    temporary="$(mktemp -d "${config_dir}/.postfixer-checks.XXXXXX")"
    trap 'rm -f -- "$temporary"/postfixer-network-checks.pre "$temporary"/zz-postfixer-network-checks.cf; rmdir -- "$temporary"' EXIT

    cat > "$temporary/postfixer-network-checks.pre" <<'EOF_PRE'
# Managed by Postfixer.
loadplugin Mail::SpamAssassin::Plugin::Razor2
loadplugin Mail::SpamAssassin::Plugin::Pyzor
EOF_PRE

    # Use private target-side state even when imported rules point to a
    # Razor configuration below /root or in a shared configuration tree.
    cat > "$temporary/zz-postfixer-network-checks.cf" <<EOF_CONFIG
# Managed by Postfixer.
use_razor2 1
razor_config ${state_dir}/.razor/razor-agent.conf
use_pyzor 1
pyzor_path /usr/bin/pyzor
pyzor_options --homedir ${state_dir}/.pyzor
EOF_CONFIG

    for file in postfixer-network-checks.pre zz-postfixer-network-checks.cf; do
        if ! cmp -s -- "$temporary/$file" "$config_dir/$file"; then
            chmod 0644 "$temporary/$file"
            mv -fT -- "$temporary/$file" "$config_dir/$file"
        fi
    done
)

reload_spamassassin_network_checks() {
    local service

    spamassassin --lint
    for service in spamd.service spamassassin.service; do
        if systemctl is-active --quiet "$service"; then
            systemctl reload-or-restart "$service"
            break
        fi
    done
}

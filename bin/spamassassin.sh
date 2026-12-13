#!/usr/bin/env bash
# Shared SpamAssassin setup for installation, apply and migration.

spamassassin_defaults_file() {
    if [[ -n "${SPAMASSASSIN_DEFAULTS:-}" ]]; then
        printf '%s\n' "$SPAMASSASSIN_DEFAULTS"
    elif [[ -e /etc/default/spamd ]]; then
        printf '%s\n' /etc/default/spamd
    else
        printf '%s\n' /etc/default/spamassassin
    fi
}

configure_spamd_default_user() {
    # spamd preloads its checks as its fallback user before accepting mail.
    # Preserve the target's existing daemon options and environment file.
    python3 - "$(spamassassin_defaults_file)" <<'PY'
import os
from pathlib import Path
import re
import sys
import tempfile

path = Path(sys.argv[1]).resolve()
original = path.read_text() if path.exists() else ""
option = "--default-user=debian-spamd"
assignments = list(re.finditer(r"(?m)^[ \t]*(?:export[ \t]+)?OPTIONS[ \t]*=[ \t]*(.*)$", original))
if assignments:
    match = assignments[-1]
    value = match[1].rstrip()
    if value.startswith(("'", '"')):
        quote = value[0]
        if len(value) < 2 or not value.endswith(quote):
            sys.exit(f"Cannot update a multiline or unmatched OPTIONS quote in {path}")
        value = value[1:-1]
    else:
        quote = '"'
    if value.split() and value.split()[-1] == option:
        sys.exit(0)
    value = " ".join(filter(None, (value, option)))
    updated = original[:match.start(1)] + quote + value + quote + original[match.end(1):]
else:
    updated = original + ("\n" if original and not original.endswith("\n") else "")
    updated += f'OPTIONS="{option}"\n'

metadata = path.stat() if path.exists() else None
with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as pending:
    try:
        if metadata:
            os.fchown(pending.fileno(), metadata.st_uid, metadata.st_gid)
        os.fchmod(pending.fileno(), metadata.st_mode & 0o777 if metadata else 0o644)
        pending.write(updated)
        pending.close()
        os.replace(pending.name, path)
    finally:
        if os.path.exists(pending.name):
            os.unlink(pending.name)
PY
}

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
    configure_spamd_default_user
)

restart_spamassassin_network_checks() {
    local service

    spamassassin --lint
    for service in spamd.service spamassassin.service; do
        if systemctl is-active --quiet "$service"; then
            systemctl restart "$service"
            break
        fi
    done
}

#!/usr/bin/env bash
set -Eeuo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT_DIR="$(cd -- "${TEST_DIR}/.." && pwd -P)"
TMP_ROOT="$(mktemp -d /tmp/postfixer-profile-test.XXXXXX)"

trap 'rm -rf "$TMP_ROOT"' EXIT

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_log_contains() {
    local log_file="$1"
    local pattern="$2"

    grep -Fq -- "$pattern" "$log_file" || {
        printf 'Missing expected log line:\n  %s\n\nLog:\n' "$pattern" >&2
        sed -n '1,240p' "$log_file" >&2
        exit 1
    }
}

assert_log_not_contains() {
    local log_file="$1"
    local pattern="$2"

    if grep -Fq -- "$pattern" "$log_file"; then
        printf 'Unexpected log line:\n  %s\n\nLog:\n' "$pattern" >&2
        sed -n '1,240p' "$log_file" >&2
        exit 1
    fi
}

write_profile_config() {
    local role="$1"
    local config_dir="$2"
    local hostname="mail-primary.example.com"

    [[ "$role" == relay ]] && hostname="relay-1.example.com"

    mkdir -p "$config_dir"
    cat > "${config_dir}/postfixer.conf" <<EOF_CONFIG
POSTFIXER_ROLE=${role}
POSTFIXER_HOSTNAME=${hostname}
POSTFIXER_MAIL_DOMAIN=example.com
POSTFIXER_RELAYHOST=[relay-upstream.example.com]
POSTFIXER_FALLBACK_RELAYS=[relay-fallback.example.com]
POSTFIXER_CERT_DOMAIN=${hostname}
POSTFIXER_NETWORKS_FILE=${config_dir}/networks
POSTFIXER_LOCAL_DOMAINS_FILE=${config_dir}/local-domains
POSTFIXER_RELAY_DOMAINS_FILE=${config_dir}/relay-domains
POSTFIXER_RELAY_RECIPIENTS_FILE=${config_dir}/relay-recipients
POSTFIXER_TRANSPORT_FILE=${config_dir}/transport
POSTFIXER_DKIM_DIR=${config_dir}/opendkim
POSTFIXER_SPAMD_HOSTS=127.0.0.1
EOF_CONFIG

    cat > "${config_dir}/networks" <<'EOF_NETWORKS'
# Trusted network fixture with IPv4 and IPv6 entries.
127.0.0.0/8
10.0.0.0/8
[::1]/128
[2a01:299:a0::]/48
65.109.143.9
EOF_NETWORKS
    printf 'example.com\n' > "${config_dir}/local-domains"
    printf 'example.net\n' > "${config_dir}/relay-domains"
    printf 'postmaster@example.net OK\n' > "${config_dir}/relay-recipients"
    printf 'example.net relay:[mail-primary.example.com]\n' > "${config_dir}/transport"
}

run_profile_install() {
    local role="$1"
    local run_dir="${TMP_ROOT}/${role}"
    local log_file="${run_dir}/commands.log"
    local config_dir="${run_dir}/etc-postfixer"

    mkdir -p "$run_dir"
    write_profile_config "$role" "$config_dir"
    : > "$log_file"

    if ! (
        cd "$ROOT_DIR"

        # shellcheck source=../bin/common.sh
        source bin/common.sh
        # shellcheck source=../bin/customizer.sh
        source bin/customizer.sh
        # shellcheck source=../bin/submission.sh
        source bin/submission.sh

        export POSTFIXER_ETC="$config_dir"
        export POSTFIXER_CONFIG="${config_dir}/postfixer.conf"
        export SPAMASSASSIN_DEFAULTS="${run_dir}/spamassassin.defaults"
        export POSTFIXER_SPAMASSASSIN_CONFIG_DIR="${run_dir}/spamassassin"
        export POSTFIXER_SPAMASSASSIN_STATE_DIR="${run_dir}/spamd-state"
        mkdir -p "$POSTFIXER_SPAMASSASSIN_CONFIG_DIR" "$POSTFIXER_SPAMASSASSIN_STATE_DIR"
        export TEST_COMMAND_LOG="$log_file"

        require_root() { :; }
        load_os() { UBUNTU_VERSION=22.04; ARCH=amd64; }
        backup_existing_configuration() { printf 'backup_existing_configuration\n' >> "$TEST_COMMAND_LOG"; }
        configure_system_identity() { printf 'configure_system_identity %s %s\n' "$POSTFIXER_ROLE" "$POSTFIXER_HOSTNAME" >> "$TEST_COMMAND_LOG"; }
        postfixer_common_apply_postfix_configuration() { printf 'apply_postfix_configuration\n' >> "$TEST_COMMAND_LOG"; }
        configure_saslauthd() { printf 'configure_saslauthd %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        configure_courier() { printf 'configure_courier %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        configure_smtp_pam() { printf 'configure_smtp_pam %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        configure_opendkim_node() { printf 'configure_opendkim_node %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        rebuild_postfix_maps() { printf 'rebuild_postfix_maps %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        deploy_courier_certificate() { printf 'deploy_courier_certificate %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        check_mail_stack() { printf 'check_mail_stack %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"; }
        submission_certificate_ready() { return 0; }
        service_exists() { return 0; }
        install_base_stack() {
            printf 'install_base_stack %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"
            install_required_packages postfix sasl2-bin libsasl2-2 libsasl2-modules postfix-policyd-spf-python postgrey opendkim opendmarc
            install_required_packages spamd
            install_optional_packages curl wget swaks mailgraph rrdtool certbot python3-certbot
        }
        run_release_install() {
            printf 'run_release_install %s\n' "$POSTFIXER_ROLE" >> "$TEST_COMMAND_LOG"
            install_base_stack
            install_courier_from_archive
        }

        apt_has_candidate() { return 0; }
        install_required_packages() { printf 'install_required_packages %s\n' "$*" >> "$TEST_COMMAND_LOG"; }
        install_optional_packages() { printf 'install_optional_packages %s\n' "$*" >> "$TEST_COMMAND_LOG"; }
        postconf() { printf 'postconf %s\n' "$*" >> "$TEST_COMMAND_LOG"; }
        runuser() {
            [[ "$1 $2 $3" == "-u debian-spamd --" ]] || return 1
            shift 3
            "$@"
        }
        postfix() { printf 'postfix %s\n' "$*" >> "$TEST_COMMAND_LOG"; }
        systemctl() { printf 'systemctl %s\n' "$*" >> "$TEST_COMMAND_LOG"; return 0; }

        full_install > "${run_dir}/stdout.log" 2> "${run_dir}/stderr.log"
    ); then
        printf 'Profile install simulation failed for %s\n\ncommands.log:\n' "$role" >&2
        sed -n '1,240p' "$log_file" >&2
        printf '\nstdout.log:\n' >&2
        sed -n '1,240p' "${run_dir}/stdout.log" >&2
        printf '\nstderr.log:\n' >&2
        sed -n '1,240p' "${run_dir}/stderr.log" >&2
        exit 1
    fi

    local checks="${run_dir}/spamassassin/zz-postfixer-network-checks.cf"
    assert_log_contains "$checks" "razor_config ${run_dir}/spamd-state/.razor/razor-agent.conf"
    assert_log_contains "$checks" "pyzor_options --homedir ${run_dir}/spamd-state/.pyzor"
    [[ "$(stat -c '%a' "${run_dir}/spamd-state/.razor")" == 700 ]] || fail "Razor state is not private"
    [[ "$(stat -c '%a' "${run_dir}/spamd-state/.pyzor")" == 700 ]] || fail "Pyzor state is not private"

    assert_log_contains "$log_file" "configure_saslauthd ${role}"
    assert_log_contains "$log_file" "install_optional_packages curl wget swaks mailgraph rrdtool certbot python3-certbot"
    assert_log_contains "$log_file" "install_required_packages spamd"
    assert_log_contains "$log_file" "configure_smtp_pam ${role}"
    assert_log_contains "$log_file" "postconf -e smtpd_sasl_auth_enable = no"
    assert_log_contains "$log_file" "postconf -M submission/inet=submission inet n - y - - smtpd"
    assert_log_contains "$log_file" "postconf -P submission/inet/smtpd_sasl_auth_enable=yes"
    assert_log_contains "$log_file" "postconf -P submission/inet/smtpd_relay_restrictions=permit_sasl_authenticated,reject"
    assert_log_contains "$log_file" "postconf -e mynetworks = ${config_dir}/networks"
    assert_log_contains "$log_file" "postconf -e relayhost = [relay-upstream.example.com]"
    assert_log_contains "$log_file" "postconf -e smtp_fallback_relay = [relay-fallback.example.com]"
    assert_log_contains "$log_file" "postconf -e relay_domains = ${config_dir}/relay-domains"
    assert_log_contains "$log_file" "postconf -e transport_maps = hash:${config_dir}/transport"
    assert_log_contains "$log_file" "postconf -M policyd-spf/unix=policyd-spf unix - n n - 0 spawn user=policyd-spf argv=/usr/bin/policyd-spf"
    assert_log_contains "$log_file" 'postconf -M spamassassin/unix=spamassassin unix - n n - - pipe flags=Rq user=debian-spamd argv=/usr/bin/spamc -f -n 10 -t 120 -d 127.0.0.1 -e /usr/sbin/sendmail -oi -f ${sender} ${recipient}'
    assert_log_contains "$log_file" "postconf -P smtp/inet/content_filter=spamassassin"
    assert_log_contains "$log_file" "postconf -P submission/inet/content_filter=spamassassin"
    grep -Fqx 'ENABLED=1' "${run_dir}/spamassassin.defaults" || fail "spamd was not enabled"
    grep -Fqx 'OPTIONS="--create-prefs --max-children 5 --helper-home-dir -i 127.0.0.1 --default-user=debian-spamd"' "${run_dir}/spamassassin.defaults" || \
        fail "spamd was not restricted to loopback"

    if [[ "$role" == inout ]]; then
        assert_log_contains "$log_file" "configure_courier inout"
        assert_log_contains "$log_file" 'postconf -e mydestination = $myhostname, localhost.$mydomain, localhost,'
        assert_log_contains "$log_file" "postconf -e home_mailbox = Maildir/"
    else
        assert_log_not_contains "$log_file" "configure_courier relay"
        assert_log_contains "$log_file" "postconf -e local_transport = error:local mail delivery is disabled"
        assert_log_contains "$log_file" "systemctl enable saslauthd.service"
        assert_log_not_contains "$log_file" "systemctl disable --now saslauthd.service"
    fi
}

run_noble_relay_package_test() {
    local run_dir="${TMP_ROOT}/noble-relay"
    local config_dir="${run_dir}/etc-postfixer"
    local log_file="${run_dir}/commands.log"

    mkdir -p "$run_dir"
    write_profile_config relay "$config_dir"
    : > "$log_file"

    (
        cd "$ROOT_DIR"
        source bin/common.sh
        source bin/customizer.sh

        export POSTFIXER_ETC="$config_dir"
        export POSTFIXER_CONFIG="${config_dir}/postfixer.conf"

        install_base_stack() { printf 'install_base_stack\n' >> "$log_file"; }
        apt_has_candidate() { return 1; }
        postfixer_common_install_courier_from_jammy_packages() { printf 'jammy_courier\n' >> "$log_file"; }
        postfixer_common_build_courier_for_noble() { printf 'built_courier\n' >> "$log_file"; }

        source bin/24.04.sh
        install_release_packages >/dev/null
    )

    assert_log_contains "$log_file" "install_base_stack"
    assert_log_not_contains "$log_file" "jammy_courier"
    assert_log_not_contains "$log_file" "built_courier"
}

run_legacy_networks_migration_test() {
    local run_dir="${TMP_ROOT}/legacy-networks"
    local config_dir="${run_dir}/etc-postfixer"

    mkdir -p "$run_dir" "$config_dir"
    cat > "${config_dir}/postfixer.conf" <<EOF_CONFIG
POSTFIXER_ROLE=relay
POSTFIXER_HOSTNAME=relay-legacy.example.com
POSTFIXER_MAIL_DOMAIN=example.com
POSTFIXER_CERT_DOMAIN=relay-legacy.example.com
POSTFIXER_NETWORKS_FILE=${config_dir}/networks
POSTFIXER_LOCAL_DOMAINS_FILE=${config_dir}/local-domains
POSTFIXER_RELAY_DOMAINS_FILE=${config_dir}/relay-domains
POSTFIXER_RELAY_RECIPIENTS_FILE=${config_dir}/relay-recipients
POSTFIXER_TRANSPORT_FILE=${config_dir}/transport
POSTFIXER_DKIM_DIR=${config_dir}/opendkim
EOF_CONFIG
    printf '198.51.100.10\n10.0.0.0/8\n' > "${run_dir}/legacy-networks"

    (
        cd "$ROOT_DIR"
        # shellcheck source=../bin/common.sh
        source bin/common.sh
        # shellcheck source=../bin/customizer.sh
        source bin/customizer.sh

        POSTFIXER_ETC="$config_dir"
        POSTFIXER_CONFIG="$config_dir/postfixer.conf"
        POSTFIXER_NETWORKS_FILE="${config_dir}/networks"
        install_networks_file() {
            local legacy="${run_dir}/legacy-networks"

            [[ -e "$POSTFIXER_NETWORKS_FILE" || -L "$POSTFIXER_NETWORKS_FILE" ]] && return 0
            install -d -m 0755 "$(dirname "$POSTFIXER_NETWORKS_FILE")"
            cp -a "$legacy" "$POSTFIXER_NETWORKS_FILE"
        }
        load_postfixer_config
    )

    cmp -s "${run_dir}/legacy-networks" "${config_dir}/networks" || \
        fail "legacy networks file was not copied into POSTFIXER_NETWORKS_FILE"
}

run_postfixer_symlink_materialization_test() {
    local run_dir="${TMP_ROOT}/symlink-materialization"
    local config_dir="${run_dir}/postfixer.d"
    local external_file="${run_dir}/external-networks"

    mkdir -p "$config_dir"
    printf '192.0.2.10\n' > "$external_file"
    ln -s "$external_file" "${config_dir}/networks"

    (
        cd "$ROOT_DIR"
        source bin/common.sh
        source bin/customizer.sh

        POSTFIXER_ETC="$config_dir"
        materialize_postfixer_data_symlinks >/dev/null
    )

    [[ -f "${config_dir}/networks" && ! -L "${config_dir}/networks" ]] || \
        fail "Postfixer data symlink was not materialized"
    cmp -s "$external_file" "${config_dir}/networks" || \
        fail "materialized Postfixer data changed content"
}

run_modular_import_test() {
    local run_dir="${TMP_ROOT}/modular-import"
    local fetched_dir="${run_dir}/fetched"
    local import_target="${run_dir}/installed"
    local output_file="${run_dir}/output.log"

    mkdir -p "$fetched_dir"
    printf 'example.net\n' > "${fetched_dir}/relaydomains"
    printf 'example.net relay:[mail.example.net]\n' > "${fetched_dir}/transport"
    printf '[smtp.example.net] user:secret\n' > "${fetched_dir}/sasl_passwd"
    printf 'myhostname = old.example.net\n' > "${fetched_dir}/main.cf"
    printf 'smtp inet n - y - - smtpd\n' > "${fetched_dir}/master.cf"
    printf 'private key fixture\n' > "${fetched_dir}/private.pem"
    printf 'generated map fixture\n' > "${fetched_dir}/transport.db"

    FETCHED_DIR="$fetched_dir" \
    IMPORT_TARGET="$import_target" \
    MIGRATION_NAME=test-import \
        bash "${ROOT_DIR}/examples/migrations/import-postfix-server.sh" --install-modular \
        > "$output_file" 2>&1

    [[ -f "${import_target}/relaydomains" ]] || fail "relay domains were not imported"
    [[ -f "${import_target}/transport" ]] || fail "transport map was not imported"
    [[ -f "${import_target}/README.import" ]] || fail "import manifest was not generated"
    [[ ! -e "${import_target}/sasl_passwd" ]] || fail "SMTP credentials were imported"
    [[ ! -e "${import_target}/main.cf" ]] || fail "main.cf was imported"
    [[ ! -e "${import_target}/master.cf" ]] || fail "master.cf was imported"
    [[ ! -e "${import_target}/private.pem" ]] || fail "private key material was imported"
    [[ ! -e "${import_target}/transport.db" ]] || fail "generated map database was imported"
    grep -Fq 'not active until main.cf references them' "$output_file" || \
        fail "import activation warning was not printed"
}

run_importer_ssh_policy_test() {
    local importer="${ROOT_DIR}/examples/migrations/import-postfix-server.sh"

    grep -Fq 'SSH_BATCH_OPTIONS=(-o BatchMode=yes' "$importer" || \
        fail "importer does not require non-interactive SSH authentication"
    grep -Fq "RSYNC_SSH_COMMAND='ssh -o BatchMode=yes" "$importer" || \
        fail "rsync does not require non-interactive SSH authentication"
    grep -Fq 'REMOTE_HOME_ROOT="${REMOTE_HOME_ROOT:-/home}"' "$importer" || \
        fail "importer does not default mailbox discovery to /home"
    grep -Fq -- '-type d -name Maildir' "$importer" || \
        fail "importer does not discover all Maildir directories"
}

run_maildir_sync_test() {
    local run_dir="${TMP_ROOT}/maildir-sync"
    local mock_dir="${run_dir}/mock-bin"
    local staging_dir="${run_dir}/staging"
    local ssh_log="${run_dir}/ssh.log"
    local rsync_log="${run_dir}/rsync.log"

    mkdir -p "$mock_dir"

    cat > "${mock_dir}/ssh" <<'EOF_SSH'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "$SSH_LOG"

case "$*" in
    *'find /home'*)
        printf 'alice\t/home/alice/Maildir\ntestmailserver\t/home/testmail/Maildir\n'
        ;;
    *'getent passwd'*)
        while IFS= read -r user; do
            if [[ "$user" == testmailserver ]]; then
                printf '%s:x:1000:1000::/home/testmail:/bin/bash\n' "$user"
            else
                printf '%s:x:1000:1000::/home/%s:/bin/bash\n' "$user" "$user"
            fi
        done
        ;;
    *'getent shadow'*)
        while IFS= read -r user; do
            printf '%s:hash:1:0:99999:7:::\n' "$user"
        done
        ;;
    *'getent group'*)
        while IFS= read -r gid; do
            printf 'mail%s:x:%s:\n' "$gid" "$gid"
        done
        ;;
esac
EOF_SSH

    cat > "${mock_dir}/rsync" <<'EOF_RSYNC'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "$RSYNC_LOG"
EOF_RSYNC
    cat > "${mock_dir}/getent" <<'EOF_GETENT'
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "$1" == passwd && "$2" == alice ]]; then
    printf '%s\n' 'alice:x:1000:1000::/tmp/postfixer-test-home/alice:/bin/bash'
elif [[ "$1" == passwd && "$2" == testmailserver ]]; then
    printf '%s\n' 'testmailserver:x:1000:1000::/tmp/postfixer-test-home/testmail:/bin/bash'
fi
EOF_GETENT
    cat > "${mock_dir}/chown" <<'EOF_CHOWN'
#!/usr/bin/env bash
set -Eeuo pipefail
exit 0
EOF_CHOWN
    chmod 0755 "${mock_dir}/ssh" "${mock_dir}/rsync" "${mock_dir}/getent" "${mock_dir}/chown"

    PATH="${mock_dir}:${PATH}" SSH_LOG="$ssh_log" RSYNC_LOG="$rsync_log" \
    REMOTE=root@mail-old.example.com STAGING_DIR="$staging_dir" \
        bash "${ROOT_DIR}/examples/migrations/import-postfix-server.sh" --fetch-maildir-users \
        >/dev/null

    PATH="${mock_dir}:${PATH}" SSH_LOG="$ssh_log" RSYNC_LOG="$rsync_log" \
    REMOTE=root@mail-old.example.com STAGING_DIR="$staging_dir" \
        bash "${ROOT_DIR}/examples/migrations/import-postfix-server.sh" --fetch-maildirs \
        >/dev/null

    if PATH="${mock_dir}:${PATH}" SSH_LOG="$ssh_log" RSYNC_LOG="$rsync_log" \
        REMOTE=root@mail-old.example.com STAGING_DIR="$staging_dir" \
        bash "${ROOT_DIR}/examples/migrations/import-postfix-server.sh" --fetch-maildirs-final \
        >/dev/null 2>&1; then
        fail "final Maildir synchronization ran without source-frozen confirmation"
    fi

    PATH="${mock_dir}:${PATH}" SSH_LOG="$ssh_log" RSYNC_LOG="$rsync_log" \
    REMOTE=root@mail-old.example.com STAGING_DIR="$staging_dir" \
    FINAL_SYNC_CONFIRM=source-frozen TARGET_HOME_ROOT=/tmp/postfixer-test-home \
        bash "${ROOT_DIR}/examples/migrations/import-postfix-server.sh" --fetch-maildirs-final \
        >/dev/null

    grep -Fxq alice "${staging_dir}/maildir-users.txt" || fail "alice Maildir was not discovered"
    grep -Fxq testmailserver "${staging_dir}/maildir-users.txt" || \
        fail "account with a differently named home directory was not discovered"
    grep -Fq 'alice:x:1000:1000::/home/alice:/bin/bash' "${staging_dir}/passwd.maildir-users" || \
        fail "alice passwd entry was not staged"
    grep -Fq 'testmailserver:x:1000:1000::/home/testmail:/bin/bash' "${staging_dir}/passwd.maildir-users" || \
        fail "testmailserver passwd entry was not staged"
    grep -Fq 'alice:hash:' "${staging_dir}/shadow.maildir-users" || \
        fail "alice shadow hash was not staged"
    grep -Fq 'testmailserver:hash:' "${staging_dir}/shadow.maildir-users" || \
        fail "testmailserver shadow hash was not staged"
    grep -Fq 'mail1000:x:1000:' "${staging_dir}/group.maildir-users" || \
        fail "primary group entry was not staged"
    [[ "$(stat -c '%a' "${staging_dir}/passwd.maildir-users")" == 600 ]] || \
        fail "staged passwd entries are not mode 0600"
    [[ "$(stat -c '%a' "${staging_dir}/shadow.maildir-users")" == 600 ]] || \
        fail "staged shadow entries are not mode 0600"
    [[ "$(stat -c '%a' "${staging_dir}/group.maildir-users")" == 600 ]] || \
        fail "staged group entries are not mode 0600"
    [[ -d "${staging_dir}/maildirs/alice/Maildir" ]] || fail "alice Maildir staging was not created"
    [[ -d "${staging_dir}/maildirs/testmailserver/Maildir" ]] || \
        fail "testmailserver Maildir staging was not created"
    grep -Fq -- '-o BatchMode=yes' "$ssh_log" || fail "SSH synchronization did not use BatchMode"
    grep -Fq -- '-e ssh -o BatchMode=yes -o ConnectTimeout=10' "$rsync_log" || \
        fail "rsync synchronization did not use passwordless SSH options"
    grep -Fq 'root@mail-old.example.com:/home/alice/Maildir/' "$rsync_log" || \
        fail "rsync did not fetch alice from /home"
    grep -Fq 'root@mail-old.example.com:/home/testmail/Maildir/' "$rsync_log" || \
        fail "rsync did not use the passwd-backed home path for testmailserver"
    [[ "$(grep -Fc -- '--delete' "$rsync_log")" == 4 ]] || \
        fail "only confirmed final Maildir synchronization should use --delete"
}

run_profile_install inout
run_profile_install relay
run_noble_relay_package_test
run_legacy_networks_migration_test
run_postfixer_symlink_materialization_test
run_modular_import_test
run_importer_ssh_policy_test
run_maildir_sync_test

printf 'profile install tests passed\n'

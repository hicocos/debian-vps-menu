#!/usr/bin/env bash
# Usage: bash regress-update.sh [patched-repository-directory]
# Real Debian userspace, offline HTTP fixtures. No host shortcut is written.
# Requires Bash, coreutils, awk, grep, sed and util-linux (mount + unshare).
set -euo pipefail

die() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS %s\n' "$*"; }
usage() { echo "Usage: bash $0 [patched repository directory]"; exit 2; }
old_ref=8f4905391f6164e29b3766fee2065a4db317edf4
head_ref=000a17bc26cb05de7779a739264af525ecaef31e

if [[ ${1:-} != --worker ]]; then
    [[ $# -le 1 ]] || usage
    script=$(realpath -- "$0")
    repo=$(realpath -- "${1:-.}")
    for name in 13 debian12menu.sh debian12menu.sh.sha256; do
        [[ -f "$repo/$name" ]] || die "missing $repo/$name (apply the patch first)"
    done
    . /etc/os-release
    case "$ID:$VERSION_ID" in debian:12|debian:13) ;; *) die "run under Debian 12 or 13";; esac
    printf 'System: %s, %s; downloads use offline fixtures.\n' "$PRETTY_NAME" "$(dpkg --print-architecture)"
    test_root=$(mktemp -d)
    trap 'rm -rf -- "$test_root"' EXIT
    mkdir "$test_root/shortcut"
    # Save exact historic files while the normal git installation is visible.
    for ref in "$old_ref" "$head_ref"; do
        if ! git -C "$repo" show "$ref:debian12menu.sh" > "$test_root/old-$ref" 2>/dev/null; then
            rm -f -- "$test_root/old-$ref"
        fi
    done
    if [[ $EUID != 0 ]]; then
        bash -c '
            source "$1/debian12menu.sh"
            SHORTCUT_PATH="$2/13"
            install_shortcut && ! update_self && [[ ! -e "$SHORTCUT_PATH" ]]
        ' _ "$repo" "$test_root" > "$test_root/nonroot.log" || die "non-root restrictions"
        pass "non-root install/update restrictions"
    else
        echo "SKIP non-root check (run as an ordinary user to cover it)"
    fi
    ns=(unshare --mount --net --propagation private)
    if [[ $EUID != 0 ]] || ! "${ns[@]}" true 2>/dev/null; then
        ns+=(--user --map-root-user)
    fi
    "${ns[@]}" true 2>/dev/null || die "mount and network namespaces unavailable; use a Debian VM, or a disposable container with mount namespace capability"
    "${ns[@]}" bash -ec '
        mount --bind "$1/shortcut" /usr/local/bin
        exec bash "$2" --worker "$1" "$3" "$4"
    ' _ "$test_root" "$script" "$repo" "$VERSION_ID"
    exit
fi

[[ $# -eq 4 ]] || usage
work=$2
repo=$3
debian=$4
target=/usr/local/bin/13
[[ $EUID == 0 && "$work/shortcut" -ef /usr/local/bin ]] ||
    die "worker requires an isolated /usr/local/bin mount"
menu=$repo/debian12menu.sh
launcher=$repo/13
mock=$work/bin
server=$work/server
log=$work/output
export TMPDIR=$work/temp SERVER=$server REQUESTS=$work/requests INJECT=$work/inject
mkdir "$mock" "$server" "$TMPDIR"
: > "$REQUESTS"

# Give product processes only the programs used by the installer/updater.
# No real HTTP client or server administration program is reachable on this PATH.
for bin in bash mktemp cat awk sed grep head tail sort cut cp chmod install mv rm mkdir \
           timeout sha256sum cmp basename dirname realpath readlink tr stat flock dpkg wc id env rmdir; do
    ln -s "$(command -v "$bin")" "$mock/$bin"
done
cat > "$work/download" <<'MOCK'
#!/bin/bash
set -eu
out= url=
while (($#)); do
    case $1 in
        -o|-O|-qO|--output|--output-document) shift; out=$1 ;;
        --output-document=*) out=${1#*=} ;;
        https://*) url=$1 ;;
    esac
    shift
done
printf '%s %s\n' "${0##*/}" "$url" >> "$REQUESTS"
base=https://raw.githubusercontent.com/hicocos/debian-vps-menu
if [[ -f $SERVER/short-ref-unavailable && $url == "$base/main/debian12menu.sh" ]]; then exit 22; fi
case $url in
    "$base/refs/heads/main/debian12menu.sh"|"$base/main/debian12menu.sh") file=$SERVER/debian12menu.sh ;;
    "$base/refs/heads/main/debian12menu.sh.sha256") file=$SERVER/debian12menu.sh.sha256 ;;
    *) exit 22 ;;
esac
[[ -f $file ]] || exit 22
if [[ -n $out && $out != - ]]; then /bin/cp -- "$file" "$out"; else /bin/cat -- "$file"; fi
MOCK
chmod 755 "$work/download"
ln -s "$work/download" "$mock/curl"
ln -s "$work/download" "$mock/wget"

# Fail only the selected atomic rename. Assert the fault is actually reached.
rm "$mock/mv"
cat > "$mock/mv" <<'MOCK'
#!/bin/bash
if [[ -f $INJECT && $(< "$INJECT") == interrupt && ${!#} == /usr/local/bin/13 ]]; then
    /bin/mv "$INJECT" "$INJECT.hit" && /bin/mv "$@" && kill -TERM "$PPID"
    exit $?
fi
if [[ -f $INJECT && ${!#} == "$(< "$INJECT")" ]]; then
    /bin/mv "$INJECT" "$INJECT.hit"
    exit 1
fi
exec /bin/mv "$@"
MOCK
chmod 755 "$mock/mv"

run() { timeout 15 env PATH="$mock" "$@" > "$log" 2>&1; }
must_run() { run "$@" || { cat "$log" >&2; die "command failed: $*"; }; }
must_fail() { local rc=0; run "$@" || rc=$?; (( rc > 0 && rc < 124 )) || die "expected failure: $* (status $rc)"; }
same() { cmp -s -- "$1" "$2" || die "byte mismatch: $1 and $2"; }
absent() { [[ ! -e $1 && ! -L $1 ]] || die "unexpected file: $1"; }
rehash() { (cd "$server" && sha256sum debian12menu.sh > debian12menu.sh.sha256); }
publish() { cp -- "$1" "$server/debian12menu.sh"; rehash; }
seed() { install -m 755 -- "$1" "$target"; rm -f -- "$target.bak"; }
# Call the real updater in a subshell to observe its status on failures.
# Successful updates also exercise the command's normal menu restart.
updater() { "$@" bash -c 'source "$1"; update_self' _ "$menu"; }
answer=$'y\n0\n'
check_intact() { same "$target" "$1"; [[ -x $target ]] || die "shortcut lost execute permission"; }
rejected_download() {
    must_fail bash "$launcher" --version
    updater must_fail <<< "$answer"
    check_intact "$menu"
    absent "$target.bak"
}
expect_request() { grep -F -- "$1" "$REQUESTS" >/dev/null || die "expected request: $1"; }

bash -n "$launcher"
bash -n "$menu"
(cd "$repo" && sha256sum --status -c debian12menu.sh.sha256) || die "shipped checksum mismatch"
publish "$menu"
must_run bash "$launcher" --version
version=$(sed -n 's/^SCRIPT_VERSION="\([0-9.]*\)"$/\1/p' "$menu")
[[ -n $version && $(< "$log") == "debian12menu.sh v$version" ]] || die "launcher --version"
absent "$target"
must_run bash "$launcher" --preview <<< 0
grep -F '[预览模式]' "$log" >/dev/null || die "preview flag was not forwarded"
absent "$target"
pass "manifest, --version, preview option forwarding and no installation"

must_run bash "$launcher" <<< 0
check_intact "$menu"
grep -F "Debian $debian VPS" "$log" >/dev/null || die "wrong OS detection"
must_run "$target" --version
[[ $(< "$log") == "debian12menu.sh v$version" ]] || die "installed version"
pass "bootstrap -> real menu -> installed executable /usr/local/bin/13"

# Exercise both download entry points against each independent failure.
for kind in mismatch missing-hash bad-hash missing-script empty html syntax version duplicate; do
    publish "$menu"
    case $kind in
        mismatch) echo '# changed after checksum' >> "$server/debian12menu.sh" ;;
        missing-hash) rm "$server/debian12menu.sh.sha256" ;;
        bad-hash) echo 'malformed' > "$server/debian12menu.sh.sha256" ;;
        missing-script) rm "$server/debian12menu.sh" ;;
        # For these cases the checksum matches the invalid content.
        empty) : > "$server/debian12menu.sh"; rehash ;;
        html) echo '<html>error</html>' > "$server/debian12menu.sh"; rehash ;;
        syntax) echo 'if true; then' >> "$server/debian12menu.sh"; rehash ;;
        version) sed -i 's/^SCRIPT_VERSION=.*/SCRIPT_VERSION="vnext"/' "$server/debian12menu.sh"; rehash ;;
        duplicate) echo 'SCRIPT_VERSION="1.0.0"' >> "$server/debian12menu.sh"; rehash ;;
    esac
    rejected_download
done
pass "installer and updater reject nine bad download, checksum, format and version fixtures"

publish "$menu"
printf 'keep prior backup\n' > "$target.bak"
cp "$target.bak" "$work/prior-backup"
before=$(stat -c '%d:%i' "$target")
updater must_run <<< "$answer"
[[ $(stat -c '%d:%i' "$target") == "$before" ]] || die "identical update rewrote the shortcut"
same "$target.bak" "$work/prior-backup"
pass "identical bytes leave shortcut inode and previous backup untouched"

cp "$menu" "$work/revision"
printf '\n# same-version regression fixture\n' >> "$work/revision"
publish "$work/revision"
updater must_run <<< n
check_intact "$menu"
same "$target.bak" "$work/prior-backup"
updater must_run < /dev/null
check_intact "$menu"
same "$target.bak" "$work/prior-backup"
# This runs menu option 9 and confirms a same-version content change.
must_run "$target" <<< $'9\ny\n0\n'
check_intact "$work/revision"
same "$target.bak" "$menu"
pass "same-version repair requires consent, saves the old bytes and restarts via 13"

sed 's/^SCRIPT_VERSION="[^"]*"/SCRIPT_VERSION="1.5.0"/' "$menu" > "$work/older"
publish "$work/older"
updater must_run <<< "$answer"
check_intact "$work/revision"
same "$target.bak" "$menu"
# A stale running menu must also respect a newer installed copy.
sed 's/^SCRIPT_VERSION="[^"]*"/SCRIPT_VERSION="99.0.0"/' "$menu" > "$work/newer"
seed "$work/newer"
publish "$menu"
updater must_run <<< "$answer"
check_intact "$work/newer"
absent "$target.bak"
pass "downgrade protection respects running and installed versions"

# Fresh launcher may be newer than the installed file. Compare with the disk copy.
seed "$work/older"
publish "$menu"
must_run bash "$launcher" <<< $'9\ny\n0\n'
check_intact "$menu"
same "$target.bak" "$work/older"
pass "bootstrap menu repairs an older on-disk shortcut"

for ref in "$old_ref" "$head_ref"; do
    if [[ ! -f "$work/old-$ref" ]]; then
        printf 'SKIP legacy %s (commit missing from local git history)\n' "$ref"
        continue
    fi
    seed "$work/old-$ref"
    : > "$REQUESTS"
    must_run "$target" <<< $'9\ny\n0\n'
    check_intact "$menu"
    same "$target.bak" "$work/old-$ref"
    old_url=$(sed -n 's/^UPDATE_URL="\(.*\)"$/\1/p' "$work/old-$ref")
    expect_request "$old_url"
    pass "historic $ref updater accepts the new release (fixture URL reachable)"
done

if [[ -f "$work/old-$old_ref" ]]; then
    seed "$work/old-$old_ref"
    touch "$server/short-ref-unavailable"
    must_run "$target" <<< $'9\n\n0\n'
    check_intact "$work/old-$old_ref"
    must_run bash "$launcher" <<< $'9\ny\n0\n'
    check_intact "$menu"
    same "$target.bak" "$work/old-$old_ref"
    rm "$server/short-ref-unavailable"
    pass "fresh launcher repairs an install whose hard-coded short URL fails"
fi

seed "$menu"
publish "$work/revision"
(
    exec 8</usr/local/bin
    flock -nx 8
    updater must_fail <<< "$answer"
    check_intact "$menu"
    absent "$target.bak"
)
pass "a busy installation lock preserves the live file and backup state"

for dest in "$target.bak" "$target"; do
    rm -f "$INJECT.hit"
    echo "$dest" > "$INJECT"
    updater must_fail <<< "$answer"
    [[ -f $INJECT.hit ]] || die "rename fault not reached: $dest"
    check_intact "$menu"
done
pass "backup-publication and shortcut-replacement faults keep the working command"

rm -f "$INJECT.hit"
echo interrupt > "$INJECT"
updater must_fail <<< "$answer"
[[ -f $INJECT.hit ]] || die "post-replacement TERM was not delivered"
check_intact "$menu"
pass "TERM immediately after replacement restores the previous executable"

# Break only the post-publication --version invocation through the installed path.
# The fixture still passes bash -n and its SHA-256 matches the manifest.
sed '2i if [[ $0 == /usr/local/bin/13 && ${1:-} == --version ]]; then exit 76; fi' \
    "$work/revision" > "$work/broken-start"
publish "$work/broken-start"
updater must_fail <<< "$answer"
check_intact "$menu"
must_run "$target" --version
pass "failed installed --version smoke check restores the old executable"

# With no previous installation, a failed preview smoke check removes the candidate.
rm -- "$target"
sed '2i if [[ $0 == /usr/local/bin/13 && ${1:-} == --preview ]]; then exit 76; fi' \
    "$menu" > "$work/broken-preview"
publish "$work/broken-preview"
must_fail bash "$launcher" <<< 0
absent "$target"
absent "$target.bak"
pass "failed first-install preview smoke check removes the unusable shortcut"
seed "$menu"

publish "$menu"
rm "$mock/curl"
: > "$REQUESTS"
must_run bash "$launcher" --version
updater must_run <<< "$answer"
expect_request 'wget https://'
pass "wget-only bootstrap and self-update"

shopt -s dotglob nullglob
leftovers=("$TMPDIR"/*)
(( ${#leftovers[@]} == 0 )) || die "download staging files left behind under TMPDIR"
for f in "$work/shortcut"/*; do
    case ${f##*/} in 13|13.bak) ;; *) die "unexpected installation staging file: ${f##*/}";; esac
done
pass "temporary downloads and installation stages cleaned"
printf 'Completed Debian %s install/update regression.\n' "$debian"

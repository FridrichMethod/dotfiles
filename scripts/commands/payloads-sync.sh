#!/bin/sh
# Install or update the payload repos (coding-agent-kit, PyMOLScripts,
# awesome-skills) now, in the foreground, through the install and update
# commands of config/payloads.tsv; each repo owns its installation, updates
# and locking (docs/payloads.md has the whole contract).
#
# `dotfiles payloads sync [ITEM...]`, which sync-payloads runs,
# installs each absent item, updates each installed one and exits 1 when one
# failed. Only a person runs it: no login or schedule does, it starts no
# background run and it keeps no state of its own. Knobs:
# DOTFILES_PAYLOAD_ITEMS (the items without arguments; default: kit pymol
# skills), DOTFILES_PAYLOAD_TIMEOUT (seconds per download or kit release
# listing, default 60).
#
# Any call without --now first prints one usage line on stderr and exits 2
# before anything else, maintenance included.

if [ "${1-}" != --now ]; then
    printf '%s\n' 'dotfiles: usage: dotfiles payloads sync [ITEM...]' >&2
    exit 2
fi
# Persistent operator maintenance refuses an explicit run too.
if [ -e "$HOME/.config/dotfiles/maintenance" ] || [ -L "$HOME/.config/dotfiles/maintenance" ]; then
    printf '%s\n' 'dotfiles: payload update refused during maintenance.' >&2
    exit 1
fi

set -fu
shift
repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd) || exit 1
if [ -r "$repo/lib/terminal.sh" ]; then
    # shellcheck source=lib/terminal.sh
    . "$repo/lib/terminal.sh"
else
    dotfiles_log() { printf '[dotfiles] [%s] %s\n' "$1" "$2" >&2; }
fi
# fail MESSAGE: one error line, then exit 1.
fail() {
    dotfiles_log error "$1"
    exit 1
}
case ${HOME-} in
    /*) ;;
    *) fail 'payload-update: HOME must be an absolute path.' ;;
esac
# quote WORD: WORD in single quotes, for a line a person pastes.
quote() {
    _q_rest=$1 _q_done='' _q_mark="'"
    while :; do
        case $_q_rest in
            *"$_q_mark"*)
                _q_done=$_q_done${_q_rest%%"$_q_mark"*}"$_q_mark\\$_q_mark$_q_mark"
                _q_rest=${_q_rest#*"$_q_mark"}
                ;;
            *) break ;;
        esac
    done
    printf '%s%s%s%s\n' "$_q_mark" "$_q_done" "$_q_rest" "$_q_mark"
}
# rerun: use sync-payloads only when the installed launcher reaches this
# checkout; otherwise name this checkout's public frontend:
# sync-payloads refuses a home without a valid config.
rerun="$(quote "$repo/dotfiles") payloads sync"
if [ -r "$repo/lib/chezmoi-guard.sh" ]; then
    # shellcheck source=lib/chezmoi-guard.sh
    . "$repo/lib/chezmoi-guard.sh"
    if configured=$(dotfiles_chezmoi_source "$HOME") &&
        [ "$configured" = "$(CDPATH='' cd -P -- "$repo" && pwd -P)" ] &&
        [ -f "$HOME/.local/bin/dotfiles" ] && [ -x "$HOME/.local/bin/dotfiles" ]; then
        rerun=sync-payloads
    fi
fi
config=$repo/config/payloads.tsv
[ -r "$config" ] || fail "payload-update: missing $config."
tab=$(printf '\t')
timeout=${DOTFILES_PAYLOAD_TIMEOUT:-60}
case $timeout in
    '' | 0 | *[!0-9]*) timeout=60 ;;
esac
connect=10
[ "$timeout" -ge 10 ] || connect=$timeout

# field ITEM FIELD: set value to config's ITEM<TAB>FIELD row; 1 without one.
field() {
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            "$1$tab$2$tab"*)
                value=${line#"$1$tab$2$tab"}
                return 0
                ;;
        esac
    done <"$config"
    value=
    return 1
}

# known ITEM: config has a row for ITEM, whatever its field.
known() {
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            "$1$tab"*) return 0 ;;
        esac
    done <"$config"
    return 1
}

# payload_script INTERPRETER SOURCE [ARG...]: run SOURCE with ARG, stdin
# closed, and return its status. A URL is first downloaded, within the
# timeout, into a fresh directory that only this user can enter and that holds
# nothing else, removed afterwards: PyMOLScripts' and awesome-skills'
# installers read files beside themselves as a checkout's, which another user
# could plant in a shared TMPDIR. Every script runs in /, which only root can
# write, never in the caller's directory, which may be shared too
# (awesome-skills' installer runs python3 -c, which imports modules from its
# working directory first), nor in the download's, whose parent may be: git,
# which the kit's installer runs outside any repository, looks for one from
# its working directory upwards, so it would read a TMPDIR/.git another user
# made (safe.directory = * turns its ownership check off). The installers
# find their own files through their path. After one failed download a run
# tries no other.
staging='' offline=''
trap '[ -z "$staging" ] || rm -rf "$staging"' 0
trap 'exit 1' HUP INT TERM
unstage() {
    [ -z "$staging" ] || rm -rf "$staging"
    staging=
}
payload_script() {
    interpreter=$1 source=$2
    shift 2
    if ! command -v "$interpreter" >/dev/null 2>&1; then
        dotfiles_log error "$interpreter is not installed; it runs $source"
        return 1
    fi
    case $source in
        *://*)
            if [ -n "$offline" ]; then
                dotfiles_log error "skipped $source: a download already failed in this run"
                return 1
            fi
            offline=1
            staging=$(umask 077 && mktemp -d "${TMPDIR:-/tmp}/dotfiles-payload.XXXXXX") || return 1
            case $staging in
                /*) ;;
                *) staging=${PWD%/}/$staging ;;
            esac
            # Named as published, so the installer's $0 reads as in its README.
            download=$staging/${source##*/}
            case ${source##*/} in
                '' | .* | *[!A-Za-z0-9._-]*) download=$staging/install ;;
            esac
            download_status=1
            if command -v curl >/dev/null 2>&1; then
                curl -fsSL --connect-timeout "$connect" --max-time "$timeout" -o "$download" -- "$source" && download_status=0
            elif command -v wget >/dev/null 2>&1; then
                # wget's -T bounds idle reads, not the whole response. Use
                # an existing deadline tool; never run it without that bound.
                if command -v timeout >/dev/null 2>&1; then
                    deadline_command=timeout
                elif command -v gtimeout >/dev/null 2>&1; then
                    deadline_command=gtimeout
                else
                    unstage
                    dotfiles_log error "wget requires timeout or gtimeout; install curl instead to download $source"
                    return 1
                fi
                "$deadline_command" "$timeout" wget -q -T "$timeout" -t 1 -O "$download" -- "$source" && download_status=0
            else
                unstage
                dotfiles_log error "neither curl nor wget is installed; cannot download $source"
                return 1
            fi
            if [ "$download_status" != 0 ] || [ ! -s "$download" ]; then
                unstage
                dotfiles_log error "cannot download $source (within ${timeout}s)"
                return 1
            fi
            offline=
            set -- "$download" "$@"
            ;;
        *)
            if [ ! -f "$source" ]; then
                dotfiles_log error "$source is missing"
                return 1
            fi
            case $source in
                /*) ;;
                *) source=${PWD%/}/$source ;;
            esac
            set -- "$source" "$@"
            ;;
    esac
    script_status=0
    (cd / && exec "$interpreter" "$@" </dev/null) || script_status=$?
    unstage
    return "$script_status"
}

# release VERSION: VERSION is X.Y.Z, numbers without a leading zero, as the
# kit reads its tags.
release() {
    case $1 in *.*.*.* | *[!0-9.]* | .* | *. | *..*) return 1 ;; *.*.*) ;; *) return 1 ;; esac
    case .$1 in *.0[0-9]*) return 1 ;; esac
}

# newest_channel: set channel to the MAJOR.MINOR of the highest vX.Y.Z tag at
# the kit's releases row, listed by git ls-remote in / (see payload_script),
# within the timeout. A listing that fails counts as a failed download. When
# there is none, channel stays empty with a warning: the commands then let
# the kit choose (a first install takes its newest release's channel, an
# update keeps the installed one).
newest_channel() {
    channel=
    field kit releases
    releases=$value
    if [ -z "$releases" ]; then
        dotfiles_log warn 'kit: channel newest needs a kit releases row in config/payloads.tsv; the kit chooses its channel'
        return 0
    fi
    if ! command -v git >/dev/null 2>&1; then
        dotfiles_log warn "kit: git is not installed, so the newest release at $releases is unknown; the kit chooses its channel"
        return 0
    fi
    if [ -n "$offline" ]; then
        dotfiles_log warn "kit: skipped listing $releases: a download already failed in this run; the kit chooses its channel"
        return 0
    fi
    # A stall ends the listing anywhere; timeout(1) bounds it where it exists.
    set -- git -c http.lowSpeedLimit=1000 -c "http.lowSpeedTime=$timeout" ls-remote --tags "$releases"
    if command -v timeout >/dev/null 2>&1; then
        set -- timeout "$timeout" "$@"
    elif command -v gtimeout >/dev/null 2>&1; then
        set -- gtimeout "$timeout" "$@"
    fi
    if ! tags=$(cd / && GIT_TERMINAL_PROMPT=0 exec "$@" </dev/null 2>/dev/null); then
        offline=1
        dotfiles_log warn "kit: cannot list the releases at $releases (within ${timeout}s); the kit chooses its channel"
        return 0
    fi
    newest=$(printf '%s\n' "$tags" | while read -r _ ref; do
        version=${ref#refs/tags/v}
        [ "$version" = "$ref" ] || ! release "$version" || printf '%s\n' "$version"
    done | sort -t. -k1,1n -k2,2n -k3,3n | sed -n '$p')
    if [ -z "$newest" ]; then
        dotfiles_log warn "kit: $releases has no vX.Y.Z release; the kit chooses its channel"
        return 0
    fi
    channel=${newest%.*}
}

# installed ITEM: its unix-probe row succeeds.
installed() {
    field "$1" unix-probe || return 1
    (eval "$value") >/dev/null 2>&1
}

# run ITEM: install ITEM when absent, else update it. Sets status to the
# command's exit status and returns it.
run() {
    status=1
    action=update doing=updating
    installed "$1" || action=install doing=installing
    field kit channel
    # shellcheck disable=SC2034 # for the evaluated command
    channel=$value
    [ "$1" != kit ] || [ "$channel" != newest ] || newest_channel
    field "$1" person-status
    person=$value
    if ! field "$1" "unix-$action" && ! field "$1" unix-install; then
        dotfiles_log error "$1: config/payloads.tsv has no unix-install row"
        return 1
    fi
    dotfiles_log step "$1: $doing"
    status=0
    eval "$value" || status=$?
    case $status in
        0) dotfiles_log ok "$1: $action done" ;;
        75) dotfiles_log info "$1: another run holds its lock; run $rerun $1 again once it has finished" ;;
        "$person") dotfiles_log error "$1: stopped for a person (exit $status): do what its message says, then run $rerun $1" ;;
        *) dotfiles_log error "$1: $action failed (exit $status); retry with: $rerun $1" ;;
    esac
    return "$status"
}

if [ "$#" -eq 0 ]; then
    # shellcheck disable=SC2086 # a word list; set -f keeps it from globbing
    set -- ${DOTFILES_PAYLOAD_ITEMS-kit pymol skills}
fi
for item in "$@"; do
    known "$item" ||
        fail "payload-update: unknown item '$item'; config/payloads.tsv names kit, pymol and skills."
done

failed=0
for item in "$@"; do
    run "$item" || [ "$status" = 75 ] || failed=1
done
exit "$failed"

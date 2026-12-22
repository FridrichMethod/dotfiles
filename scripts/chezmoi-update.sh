#!/bin/sh
# Login update: one attempt per interactive session; it installs nothing and
# never retries.

case $- in
    *i*) ;;
    *) return 0 2>/dev/null || exit 0 ;;
esac
[ -z "${_DOTFILES_CHECKED:-}" ] || return 0 2>/dev/null || exit 0

# _dotfiles_update_warn MESSAGE: through ~/.profile's _dotfiles_login_warn
# (lib/terminal.sh colors) when the login dispatch sourced this file.
_dotfiles_update_warn() {
    if command -v _dotfiles_login_warn >/dev/null 2>&1; then
        _dotfiles_login_warn "$1"
    else
        printf '[dotfiles] [warn] %s\n' "$1" >&2
    fi
}

_dotfiles_chezmoi_update() (
    [ "${DOTFILES_AUTO_UPDATE:-1}" != 0 ] || return 0
    # Fixed paths also work before a source checkout/library can be located.
    if [ -e "$HOME/.config/dotfiles/maintenance" ] || [ -L "$HOME/.config/dotfiles/maintenance" ]; then
        return 0
    fi
    # Read only the first top-level sourceDir line of the config, to locate
    # the shared validator there; every path below comes from its result.
    [ -f "$HOME/.config/chezmoi/chezmoi.toml" ] && [ ! -L "$HOME/.config/chezmoi/chezmoi.toml" ] || return 1
    _df_source=''
    while IFS= read -r _df_line || [ -n "$_df_line" ]; do
        case ${_df_line#"${_df_line%%[![:blank:]]*}"} in '['*) break ;; esac
        case $_df_line in
            'sourceDir = "/'*'"')
                _df_source=${_df_line#'sourceDir = "'}
                _df_source=${_df_source%'"'}
                break
                ;;
        esac
    done <"$HOME/.config/chezmoi/chezmoi.toml"
    [ -n "$_df_source" ] && [ -r "$_df_source/lib/chezmoi-guard.sh" ] || return 1
    # shellcheck source=lib/chezmoi-guard.sh
    . "$_df_source/lib/chezmoi-guard.sh"
    _df_source=$(dotfiles_chezmoi_source "$HOME") || return 1
    _df_home=$(CDPATH='' cd -P -- "$HOME" && pwd -P) || return 1
    # Lost or empty state would make apply treat a foreign target as a first
    # apply, so a missing or empty state database refuses the update.
    [ -f "$_df_home/.local/state/chezmoi/chezmoi.boltdb" ] &&
        [ -s "$_df_home/.local/state/chezmoi/chezmoi.boltdb" ] || return 1
    case $_df_source in
        *OneDrive*)
            _dotfiles_update_warn 'Automatic update skipped for OneDrive; use the documented independent-clone procedure.'
            return 0
            ;;
    esac
    _df_chezmoi=$(command -v chezmoi) || return 1
    command -v git >/dev/null 2>&1 || return 1

    # Prevent inherited repository selection or injected config from redirecting
    # the clean-tree check or chezmoi's Git update. Keep ordinary SSH host config.
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
    unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
    export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false
    export GCM_INTERACTIVE=never GIT_SSH_VARIANT=ssh
    export GIT_SSH_COMMAND='ssh -oBatchMode=yes -oConnectTimeout=10 -oConnectionAttempts=1'
    export GIT_HTTP_LOW_SPEED_LIMIT=1 GIT_HTTP_LOW_SPEED_TIME=15
    # No credential helper or Git hook can prompt/run during unattended update.
    export GIT_CONFIG_COUNT=4
    export GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=
    export GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1=/dev/null
    export GIT_CONFIG_KEY_2=maintenance.auto GIT_CONFIG_VALUE_2=false
    export GIT_CONFIG_KEY_3=gc.auto GIT_CONFIG_VALUE_3=0
    [ "$(git -C "$_df_source" rev-parse --show-toplevel 2>/dev/null)" = "$_df_source" ] || return 1
    # Terminals and editors reopened together all log in at once, and their pulls
    # would share FETCH_HEAD, the remote-tracking ref and the index, failing each
    # other. One login updates and the others leave it to that one. A lock older
    # than ten minutes was abandoned; a state directory that cannot hold one
    # leaves the update unserialized.
    _df_lock=$_df_home/.local/state/chezmoi/dotfiles-update.lock
    [ -z "$(find "$_df_lock" -prune -mmin +10 2>/dev/null)" ] || rmdir "$_df_lock" 2>/dev/null
    if mkdir "$_df_lock" 2>/dev/null; then
        trap 'rmdir "$_df_lock" 2>/dev/null' EXIT
        trap 'exit 1' HUP INT TERM
    elif [ -w "$_df_home/.local/state/chezmoi" ]; then
        return 0
    fi
    _df_dirty=$(git -C "$_df_source" -c core.fsmonitor=false status --porcelain --untracked-files=all --ignore-submodules=none 2>/dev/null) || return 1
    [ -z "$_df_dirty" ] || return 1

    # HOME plus all five chezmoi state paths and the working tree are explicit;
    # inherited XDG/chezmoi settings cannot redirect this home's update.
    export HOME="$_df_home"
    set -- --source "$_df_source" --working-tree "$_df_source" \
        --destination "$_df_home" --config "$_df_home/.config/chezmoi/chezmoi.toml" \
        --cache "$_df_home/.cache/chezmoi" \
        --persistent-state "$_df_home/.local/state/chezmoi/chezmoi.boltdb" \
        --mode=file --no-tty --error-on-conflict --less-interactive --no-pager --use-builtin-diff \
        --use-builtin-age=true --use-builtin-git=false --force=false
    # chezmoi's default update rebases and autostashes. Validate the effective
    # nonsecret subset of whatever local config is present, without dumping any
    # source/config/secret data.
    _df_contract=$("$_df_chezmoi" "$@" execute-template \
        '{{ if and (eq .chezmoi.config.update.command "git") (eq (toJson .chezmoi.config.update.args) "[\"-c\",\"rebase.autoStash=false\",\"-c\",\"merge.autoStash=false\",\"pull\",\"--ff-only\",\"--no-rebase\",\"--no-autostash\",\"--no-recurse-submodules\"]") (not .chezmoi.config.update.recurseSubmodules) (not .chezmoi.config.git.autoadd) (not .chezmoi.config.git.autocommit) (not .chezmoi.config.git.autopush) }}safe{{ end }}' \
        </dev/null 2>/dev/null) || return 1
    [ "$_df_contract" = safe ] || return 1
    # The login waits for this update, and no Git or SSH setting bounds an
    # unanswered HTTPS connect, a silent TLS handshake or an SSH session that
    # stalls. After 20 seconds end the fetch, which fails the update. Match only
    # git fetch and its children below this subshell: a merge or an apply that has
    # begun must finish, or it would leave a dirty source or a partial home. The
    # watch ends within a second of the subshell.
    _df_self=$(exec /bin/sh -c 'echo "$PPID"')
    (
        _df_waited=0
        while sleep 1 && kill -0 "$_df_self"; do
            _df_waited=$((_df_waited + 1))
            [ "$_df_waited" -ge 20 ] || continue
            ps -A -o pid= -o ppid= -o args= | awk -v self="$_df_self" '
                { parent[$1] = $2; if ($3 ~ /(^|\/)git$/ && $4 == "fetch") fetch[$1] = 1 }
                END {
                    for (pid in parent) {
                        found = 0
                        for (p = pid; p in parent && p != self && p > 1; p = parent[p]) if (p in fetch) found = 1
                        if (found && p == self) print pid
                    }
                }' | while read -r _df_pid; do kill "$_df_pid"; done
        done
    ) </dev/null >/dev/null 2>&1 &
    # Less-interactive also refuses preexisting new targets with no entry in
    # chezmoi's state; error-on-conflict alone can silently adopt/overwrite them.
    # The fetch limit above bounds network failures; builtin age and closed
    # stdin avoid unlock prompts. chezmoi's output is not a secret-redaction
    # boundary.
    # Preserve shared parent modes. Missing parents require reviewed operator
    # preparation before an unattended update can apply their children.
    "$_df_chezmoi" "$@" update --apply --exclude=dirs --recurse-submodules=false </dev/null >/dev/null 2>&1
)

if ! _dotfiles_chezmoi_update; then
    _dotfiles_update_warn 'Update did not complete; inspect the config, source, backend and destination privately before retrying.'
fi
export _DOTFILES_CHECKED=1
unset -f _dotfiles_chezmoi_update _dotfiles_update_warn

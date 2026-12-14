# shellcheck shell=bash disable=SC2034
# SC2034 is off file-wide: this library defines globals (EXIT_*, DOT_OS,
# DOT_PROFILES, ...) that only the scripts sourcing it read.
# Shared helpers for doctor.sh, bootstrap.sh, install-arch.sh and
# validate-manifests.sh. This file is code (reviewed), never data.
#
# Compatibility: Bash 3.2 (macOS /bin/bash). Do not use associative arrays,
# mapfile/readarray, ${var,,}, declare -n, [[ -v ]], or "${arr[@]}" on
# possibly empty arrays under `set -u` (use ${arr[@]+"${arr[@]}"}).

# Guard against double sourcing.
if [ -n "${DOT_COMMON_LOADED:-}" ]; then
    return 0
fi
DOT_COMMON_LOADED=1

# Exit codes shared by the scripts (documented in docs/bootstrap.md).
EXIT_OK=0
EXIT_FAIL=1
EXIT_USAGE=2
EXIT_UNSUPPORTED=3
EXIT_REFUSED=4

# Regular expressions for package names (validated before any use).
PACMAN_NAME_RE='^[a-z0-9@_+][a-z0-9@._+-]*$'
BREW_NAME_RE='^[A-Za-z0-9@_+][A-Za-z0-9@._+-]*(/[A-Za-z0-9@._+-]+){0,2}$'

# ---------------------------------------------------------------- output --

dot_err() {
    printf '%s\n' "$*" >&2
}

dot_die() {
    # dot_die EXIT_CODE message...
    local code="$1"
    shift
    printf 'Error: %s\n' "$*" >&2
    exit "$code"
}

# Report counters (doctor). Kept as plain globals for Bash 3.2.
DOT_N_OK=0
DOT_N_WARN=0
DOT_N_FAIL=0
DOT_N_SKIP=0

dot_report() {
    # dot_report OK|WARN|FAIL|SKIP message
    local state="$1"
    shift
    case "$state" in
        OK)   DOT_N_OK=$((DOT_N_OK + 1)) ;;
        WARN) DOT_N_WARN=$((DOT_N_WARN + 1)) ;;
        FAIL) DOT_N_FAIL=$((DOT_N_FAIL + 1)) ;;
        SKIP) DOT_N_SKIP=$((DOT_N_SKIP + 1)) ;;
        *)    dot_die "$EXIT_FAIL" "internal: unknown report state $state" ;;
    esac
    printf '[%-4s] %s\n' "$state" "$*"
}

dot_section() {
    printf '\n== %s ==\n' "$*"
}

# ---------------------------------------------------------------- paths ---

dot_repo_root() {
    # Absolute, symlink-resolved path of the repository that contains the
    # calling script (scripts/<name>.sh -> repo root). Avoids readlink -f
    # and realpath, which differ between GNU and BSD.
    local src="$1" dir
    dir=$(cd -P "$(dirname "$src")/.." 2>/dev/null && pwd -P) || return 1
    printf '%s\n' "$dir"
}

dot_file_mode() {
    # Octal permission bits of a path, GNU or BSD stat.
    local path="$1" mode
    if mode=$(stat -c '%a' "$path" 2>/dev/null); then
        printf '%s\n' "$mode"
    elif mode=$(stat -f '%Lp' "$path" 2>/dev/null); then
        printf '%s\n' "$mode"
    else
        return 1
    fi
}

dot_is_linked_worktree() {
    # True when DIR is a linked Git worktree (its .git is a file). Works
    # without git being installed.
    local dir="$1"
    [ -f "$dir/.git" ] && grep -q '^gitdir: ' "$dir/.git" 2>/dev/null
}

# ------------------------------------------------------------- platform ---

DOT_OS=""
DOT_MACHINE=""

dot_detect_platform() {
    # Sets DOT_OS to arch | macos | unsupported and DOT_MACHINE to uname -m.
    # /etc/os-release is parsed with grep, never sourced. DOTFILES_OS_RELEASE
    # exists only so the tests can point at a fixture.
    local kernel os_release id
    kernel=$(uname -s 2>/dev/null || printf 'unknown')
    DOT_MACHINE=$(uname -m 2>/dev/null || printf 'unknown')
    case "$kernel" in
        Darwin)
            DOT_OS="macos"
            ;;
        Linux)
            os_release="${DOTFILES_OS_RELEASE:-/etc/os-release}"
            id=""
            if [ -r "$os_release" ]; then
                id=$(grep -E '^ID=' "$os_release" 2>/dev/null | head -n 1 |
                    sed -e 's/^ID=//' -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'\$//") || id=""
            fi
            if [ "$id" = "arch" ]; then
                DOT_OS="arch"
            else
                DOT_OS="unsupported"
            fi
            ;;
        *)
            DOT_OS="unsupported"
            ;;
    esac
}

# -------------------------------------------------------------- profiles --

dot_profiles_for_os() {
    case "$1" in
        arch)  printf '%s\n' essential development desktop system apps extras intel thirdparty aur ;;
        macos) printf '%s\n' essential development extras apps ;;
        *)     return 1 ;;
    esac
}

DOT_DEFAULT_PROFILES="essential,development"

dot_profile_manifest() {
    # dot_profile_manifest REPO OS PROFILE -> manifest path
    local repo="$1" os="$2" profile="$3"
    case "$os:$profile" in
        arch:intel)    printf '%s\n' "$repo/packages/arch/hardware-intel.txt" ;;
        arch:*)        printf '%s\n' "$repo/packages/arch/$profile.txt" ;;
        macos:*)       printf '%s\n' "$repo/packages/macos/Brewfile.$profile" ;;
        *)             return 1 ;;
    esac
}

dot_profile_is_manual() {
    # Profiles whose packages are never installed automatically.
    case "$1:$2" in
        arch:aur|arch:thirdparty) return 0 ;;
        *) return 1 ;;
    esac
}

DOT_PROFILES=""

dot_parse_profiles() {
    # dot_parse_profiles OS "a,b,c" -> sets DOT_PROFILES (space separated,
    # de-duplicated, input order kept). Returns 1 with a message on error.
    local os="$1" list="$2" item p known valid seen=" " out=""
    case "$list" in
        ''|,*|*,|*,,*)
            dot_err "Invalid profile list: '$list'"
            return 1
            ;;
    esac
    valid=$(dot_profiles_for_os "$os") || {
        dot_err "No profiles for platform: $os"
        return 1
    }
    local old_ifs="$IFS"
    IFS=','
    set -f   # no pathname expansion of user input such as '*'
    # shellcheck disable=SC2086
    set -- $list
    set +f
    IFS="$old_ifs"
    for item in "$@"; do
        case "$item" in
            *[!a-z]*|'')
                dot_err "Invalid profile name: '$item'"
                return 1
                ;;
        esac
        known=0
        for p in $valid; do
            [ "$p" = "$item" ] && known=1
        done
        if [ "$known" -ne 1 ]; then
            dot_err "Unknown profile for $os: '$item' (valid: $(printf '%s' "$valid" | tr '\n' ' '))"
            return 1
        fi
        case "$seen" in
            *" $item "*) ;;
            *)
                seen="$seen$item "
                out="${out:+$out }$item"
                ;;
        esac
    done
    DOT_PROFILES="$out"
}

# ------------------------------------------------------------- manifests --

dot_manifest_read() {
    # Print the package names of a pacman manifest, one per line.
    # Accepted lines: blank, '# comment', 'name', 'name   # comment'.
    # Anything else is an error (reported on stderr, return 1). The file is
    # read as data: nothing is evaluated, expanded or sourced.
    local file="$1" line name rest n=0 bad=0
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
        dot_err "$file: manifest not found or unreadable"
        return 1
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        line="${line%%#*}"
        # trim (portable, no extglob)
        line=$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [ -z "$line" ] && continue
        name="${line%%[[:space:]]*}"
        rest="${line#"$name"}"
        if [ -n "$rest" ]; then
            dot_err "$file:$n: more than one token on a line"
            bad=1
            continue
        fi
        if ! printf '%s\n' "$name" | grep -Eq "$PACMAN_NAME_RE"; then
            dot_err "$file:$n: invalid package name"
            bad=1
            continue
        fi
        printf '%s\n' "$name"
    done < "$file"
    [ "$bad" -eq 0 ]
}

dot_brewfile_read() {
    # Print "kind name" for each entry of a Brewfile restricted to the subset
    #   tap "user/repo" | brew "name" | cask "name"   [# comment]
    # Any other Ruby construct is rejected. Also checks that a fully
    # qualified brew/cask (user/repo/name) has its tap declared earlier.
    local file="$1" line n=0 bad=0 kind name taps=" " tap
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
        dot_err "$file: Brewfile not found or unreadable"
        return 1
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        line=$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        case "$line" in
            ''|'#'*) continue ;;
        esac
        if ! printf '%s\n' "$line" |
            grep -Eq '^(tap|brew|cask) "[^"]+"([[:space:]]+#.*)?$'; then
            dot_err "$file:$n: unsupported Brewfile construct"
            bad=1
            continue
        fi
        kind="${line%% *}"
        name=$(printf '%s\n' "$line" | sed -e 's/^[a-z]* "//' -e 's/".*$//')
        if ! printf '%s\n' "$name" | grep -Eq "$BREW_NAME_RE"; then
            dot_err "$file:$n: invalid name"
            bad=1
            continue
        fi
        case "$kind" in
            tap)
                if ! printf '%s\n' "$name" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'; then
                    dot_err "$file:$n: tap must be user/repo"
                    bad=1
                    continue
                fi
                taps="$taps$name "
                ;;
            brew|cask)
                case "$name" in
                    */*/*)
                        tap="${name%/*}"
                        case "$taps" in
                            *" $tap "*) ;;
                            *)
                                dot_err "$file:$n: tap '$tap' must be declared before use"
                                bad=1
                                continue
                                ;;
                        esac
                        ;;
                    */*)
                        dot_err "$file:$n: use either 'name' or 'user/repo/name'"
                        bad=1
                        continue
                        ;;
                esac
                ;;
        esac
        printf '%s %s\n' "$kind" "$name"
    done < "$file"
    [ "$bad" -eq 0 ]
}

dot_pacman_missing() {
    # dot_pacman_missing PKG... -> print the packages that are NOT installed,
    # one per line, using `pacman -T` (local database only, no refresh).
    #
    # pacman -T exits 0 when everything is installed and 127 when something
    # is missing (printed on stdout). Any other status is a failed query
    # (database unreadable, lock, bad arguments...): return 1 so callers can
    # never mistake "query failed" for "nothing missing". 127 without output,
    # or output that names something we did not ask for, is also a failure.
    local out rc line
    out=$(LC_ALL=C pacman -T -- "$@" 2>/dev/null) && rc=0 || rc=$?
    case "$rc" in
        0)
            if [ -n "$out" ]; then
                dot_err "pacman -T: unexpected output with exit status 0"
                return 1
            fi
            ;;
        127)
            if [ -z "$out" ]; then
                dot_err "pacman -T: exit status 127 without a list of missing packages"
                return 1
            fi
            while IFS= read -r line; do
                case " $* " in
                    *" $line "*) ;;
                    *)
                        dot_err "pacman -T: unexpected output line"
                        return 1
                        ;;
                esac
            done <<OUT
$out
OUT
            printf '%s\n' "$out"
            ;;
        *)
            dot_err "pacman -T failed (exit status $rc): installed packages unknown"
            return 1
            ;;
    esac
}

# ------------------------------------------------------------------ stow --
#
# Stow reads options from ~/.stowrc and ./.stowrc and merges them with the
# command line; --adopt, --override, --defer, --dotfiles, --compat and
# --simulate given there DO apply (only -D/-R/-S and package names are
# ignored). ~/.stow-global-ignore replaces the default ignore list. To make
# every run use exactly the reviewed options, the scripts:
#   1. accept only `--no-folding` and `--ignore='REGEX'` lines in the
#      repository .stowrc (dot_stow_load_options) and pass them explicitly;
#   2. run Stow with HOME=/dev/null (no file can exist below a character
#      device, so no ~/.stowrc or ~/.stow-global-ignore is read), from "/"
#      (no ./.stowrc), without PERL5OPT/PERL5LIB/PERLLIB/PERL5DB/STOW_DIR;
#   3. accept only LINK/MKDIR operations in the simulation output
#      (dot_stow_classify): MV (--adopt), UNLINK, RMDIR or anything unknown
#      blocks the run.

DOT_STOW_OPTS=()

dot_stow_load_options() {
    # dot_stow_load_options REPO -> DOT_STOW_OPTS from REPO/.stowrc; 1 when
    # the file is missing, a symlink, or holds anything outside the allowlist.
    local file="$1/.stowrc" line re n=0 bad=0 folding=0
    DOT_STOW_OPTS=()
    if [ -L "$file" ] || [ ! -f "$file" ] || [ ! -r "$file" ]; then
        dot_err "$file: missing, unreadable or a symlink"
        return 1
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        case "$line" in
            '')
                ;;
            --no-folding)
                folding=1
                DOT_STOW_OPTS+=("--no-folding")
                ;;
            "--ignore='"*"'")
                re="${line#"--ignore='"}"
                re="${re%"'"}"
                case "$re" in
                    ''|*"'"*)
                        dot_err "$file:$n: malformed --ignore"
                        bad=1
                        ;;
                    *)
                        DOT_STOW_OPTS+=("--ignore=$re")
                        ;;
                esac
                ;;
            *)
                dot_err "$file:$n: option not allowed (only --no-folding and --ignore='REGEX')"
                bad=1
                ;;
        esac
    done < "$file"
    if [ "$folding" -ne 1 ]; then
        dot_err "$file: --no-folding is required"
        bad=1
    fi
    [ "$bad" -eq 0 ]
}

dot_stow_exec() {
    # dot_stow_exec REPO TARGET [STOW ARGS...] -> run GNU Stow on package "."
    # of REPO into TARGET with DOT_STOW_OPTS plus ARGS, isolated from every
    # resource file and Perl/Stow environment hook (see above).
    local repo="$1" target="$2"
    shift 2
    if [ -e /.stowrc ] || [ -L /.stowrc ]; then
        dot_err "/.stowrc exists: refusing to run stow"
        return 125
    fi
    (
        cd / || exit 125
        exec env -u PERL5OPT -u PERL5LIB -u PERLLIB -u PERL5DB -u STOW_DIR HOME=/dev/null \
            stow --dir="$repo" --target="$target" \
            ${DOT_STOW_OPTS[@]+"${DOT_STOW_OPTS[@]}"} "$@" .
    )
}

dot_ambiguous_names() {
    # dot_ambiguous_names REPO -> prints every path below REPO (outside .git)
    # whose name contains a control character (newline, tab, CR, ESC...) or
    # " => ", the separator of Stow's "LINK: target => source" lines: Stow
    # reports its plan one line per path, so such a name can split into
    # lines that look like other operations, or hide a different file behind
    # a tracked one (".zshrc => x" reads as ".zshrc"). Control characters are
    # printed as "?". Returns 2 when the tree cannot be scanned.
    local repo="$1" listed status nl='
'
    listed=$(cd "$repo" 2>/dev/null && LC_ALL=C find . -path ./.git -prune -o \
                 \( -name '*[[:cntrl:]]*' -o -name '* => *' \) -print0 2>/dev/null |
                 LC_ALL=C tr '\001-\037\177' '?' | LC_ALL=C tr '\000' '\n'
             printf 'rc=%s' "${PIPESTATUS[0]}")
    case "$listed" in
        *"$nl"*) status="${listed##*"$nl"}"; listed="${listed%"$nl"*}" ;;
        *) status="$listed"; listed="" ;;
    esac
    [ "$status" = "rc=0" ] || return 2
    [ -z "$listed" ] || printf '%s\n' "$listed" | sed 's|^\./||'
    return 0
}

dot_untracked_files() {
    # dot_untracked_files REPO FILES -> prints the FILES (one per line,
    # relative to REPO, e.g. Stow LINK targets) that are not in REPO's Git
    # index: local, untracked or ignored files (.env, ~/.vim/plugged copies,
    # credentials...) that must never be linked into HOME. Returns 2, printing
    # nothing, when the tracked files cannot be listed (git missing, REPO is
    # not the top of a Git work tree, git error): callers refuse to link.
    # Git's environment overrides are dropped so the answer is about REPO.
    local repo="$1" files="$2" canon top listed body status f nl='
'
    command -v git >/dev/null 2>&1 || return 2
    canon=$(cd -P "$repo" 2>/dev/null && pwd -P) || return 2
    top=$(dot_git "$repo" rev-parse --show-toplevel 2>/dev/null) || return 2
    [ -n "$top" ] && [ "$(cd -P "$top" 2>/dev/null && pwd -P)" = "$canon" ] || return 2
    # One exact query per file: a literal pathspec, NUL-separated output (no
    # quoting of names with '"', '\' or control characters). Tracked means
    # the index holds exactly that path, not only paths below it.
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        listed=$(dot_git "$repo" ls-files -z --cached --full-name -- ":(literal)$f" 2>/dev/null | tr '\000' '\n'
                 printf 'rc=%s' "${PIPESTATUS[0]}")
        case "$listed" in
            *"$nl"*) body="${listed%"$nl"*}" status="${listed##*"$nl"}" ;;
            *) body="" status="$listed" ;;
        esac
        [ "$status" = "rc=0" ] || return 2
        [ "$body" = "$f" ] || printf '%s\n' "$f"
    done <<FILES
$files
FILES
    return 0
}

dot_git() {
    # dot_git REPO ARGS... -> git on REPO, ignoring GIT_DIR, GIT_WORK_TREE
    # and similar overrides; paths printed verbatim (core.quotepath=off).
    local repo="$1"
    shift
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
        -u GIT_OBJECT_DIRECTORY -u GIT_CEILING_DIRECTORIES -u GIT_DISCOVERY_ACROSS_FILESYSTEM \
        git -C "$repo" -c core.quotepath=off "$@"
}

dot_stow_classify() {
    # dot_stow_classify OUTPUT (of `stow -v`, simulated or not) -> sets
    #   DOT_STOW_PENDING     LINK targets, sorted
    #   DOT_STOW_CONFLICTS   conflict descriptions ("  * " lines), sorted
    #   DOT_STOW_UNEXPECTED  every other operation or unknown line (MV from
    #                        --adopt, UNLINK, RMDIR, ...): never acceptable
    # Strict: a LINK line holds exactly one " => " and its source ends with
    # "/<target>" (package "." mirrors the target tree); any other line with
    # " => " is a fragment of a name split across lines. Both are unexpected.
    # Names that make the plan ambiguous are refused before Stow runs
    # (dot_ambiguous_names); this is the second line of defence.
    local line item src
    DOT_STOW_PENDING=""
    DOT_STOW_CONFLICTS=""
    DOT_STOW_UNEXPECTED=""
    while IFS= read -r line; do
        case "$line" in
            '')
                ;;
            'LINK: '*' => '*' => '*|'MKDIR: '*' => '*)
                DOT_STOW_UNEXPECTED="${DOT_STOW_UNEXPECTED:+$DOT_STOW_UNEXPECTED
}$line"
                ;;
            'LINK: '*' => '*)
                item="${line#"LINK: "}"
                item="${item%%" => "*}"
                src="${line#*" => "}"
                case "$src" in
                    */"$item")
                        DOT_STOW_PENDING="${DOT_STOW_PENDING:+$DOT_STOW_PENDING
}$item"
                        ;;
                    *)
                        DOT_STOW_UNEXPECTED="${DOT_STOW_UNEXPECTED:+$DOT_STOW_UNEXPECTED
}$line"
                        ;;
                esac
                ;;
            'MKDIR: '*|'WARNING: in simulation mode so not modifying filesystem.'|'All operations aborted.')
                ;;
            'WARNING! stowing '*' would cause conflicts:')
                ;;
            '  * '*)
                DOT_STOW_CONFLICTS="${DOT_STOW_CONFLICTS:+$DOT_STOW_CONFLICTS
}${line#"  * "}"
                ;;
            *)
                DOT_STOW_UNEXPECTED="${DOT_STOW_UNEXPECTED:+$DOT_STOW_UNEXPECTED
}$line"
                ;;
        esac
    done <<OUT
$1
OUT
    if [ -n "$DOT_STOW_PENDING" ]; then
        DOT_STOW_PENDING=$(printf '%s\n' "$DOT_STOW_PENDING" | LC_ALL=C sort)
    fi
    if [ -n "$DOT_STOW_CONFLICTS" ]; then
        DOT_STOW_CONFLICTS=$(printf '%s\n' "$DOT_STOW_CONFLICTS" | LC_ALL=C sort)
    fi
    return 0
}

dot_stow_platform_ignores() {
    # Extra --ignore arguments per platform, one per line.
    case "$1" in
        macos)
            printf '%s\n' '--ignore=^\.config/i3(/.*)?$' '--ignore=^\.config/i3status(/.*)?$'
            ;;
        arch)
            printf '%s\n' '--ignore=^\.local/bin/rex-yubikey$'
            ;;
    esac
}

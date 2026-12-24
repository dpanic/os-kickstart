#!/bin/bash
# shellcheck disable=SC2034  # used by the scripts that source this file
# Shared helpers for all kickstart scripts
# Source from a module script: source "$REPO_DIR/lib.sh"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
RED='\033[0;31m'
NC='\033[0m'

skip()    { echo -e "  ${GREEN}[SKIP]${NC} $1"; }
install() { echo -e "  ${YELLOW}[INSTALL]${NC} $1"; }
update()  { echo -e "  ${CYAN}[UPDATE]${NC} $1"; }
remove()  { echo -e "  ${RED}[REMOVE]${NC} $1"; }
warn()    { echo -e "  ${YELLOW}[WARNING]${NC} $1"; }
# The program shows the last [ERROR] as the reason, "said" tells finish that there is one.
error()   { echo -e "  ${RED}[ERROR]${NC} $1" >&2; [[ ! -d "${WORK:-}" ]] || : >"$WORK/said"; }

# Action flags: --update refreshes to latest, --uninstall removes
UPDATE=false
UNINSTALL=false
_CLEAN_ARGS=()
parse_update_flag() {
    UPDATE=false
    UNINSTALL=false
    _CLEAN_ARGS=()
    for a in "$@"; do
        if [[ "$a" == "--update" ]]; then
            UPDATE=true
        elif [[ "$a" == "--uninstall" ]]; then
            UNINSTALL=true
        else
            _CLEAN_ARGS+=("$a")
        fi
    done
}

detect_os() {
    case "$(uname -s)" in
        Darwin) echo "macos" ;;
        Linux)  echo "linux" ;;
        *)      echo "unknown" ;;
    esac
}

OS="$(detect_os)"

# Homebrew publishes no checksum for its installer, so this is the one that was read. It fetches
# the current Homebrew by itself; to move on, read the new one and change both lines.
BREW_COMMIT=6e00322e1cb8d4a9f048a35857771ab8a3f4eb00
BREW_SHA256=1a3e980f037257256f665a6dd3a67091d6f760e62459ea73c1bbd2e454c6530b

ensure_brew() {
    if command -v brew &>/dev/null; then
        return
    fi
    echo "Homebrew not found -- installing..."
    download "https://raw.githubusercontent.com/Homebrew/install/$BREW_COMMIT/install.sh" "$WORK/brew.sh" "$BREW_SHA256"
    /bin/bash "$WORK/brew.sh"
    eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv 2>/dev/null)"
}

is_macos() { [[ "$OS" == "macos" ]]; }
is_linux() { [[ "$OS" == "linux" ]]; }

# Reliable update for shallow git clones (git pull often fails with divergent branches)
git_update_shallow() {
    local dir="$1"
    local branch
    branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null) || branch="master"
    refuse_own_edits "$dir"
    git -C "$dir" fetch origin --depth=1 -q
    git -C "$dir" reset --hard "origin/$branch"
}

# refuse_own_edits CLONE: an update would replace the files that the user has changed in it.
refuse_own_edits() {
    [[ -e "$1/.git" && -n "$(git -C "$1" status --porcelain -uno 2>/dev/null)" ]] || return 0
    refuse "$1 has changes of your own that an update would lose, so it was not updated. To see them: git -C $1 diff"
}

# ── The record: what kickstart changed, so that uninstall takes back exactly that ─────────────
# items/<id> holds one change per line, tab separated, written before the change is made:
#   file PATH BACKUP|-   package apt|brew|cask NAME   unit NAME   dir PATH   setting WHAT OLD   line FILE TEXT
# "written" holds the checksums of the files kickstart wrote, to tell a later edit by the user.
KICKSTART_STATE_DIR="${KICKSTART_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/kickstart}"
WRITTEN="$KICKSTART_STATE_DIR/written"
# Templates the user may want to compare with outlive the menu's temporary folder here.
KICKSTART_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/kickstart"
RECORD=""

# WORK is this run's own folder, gone at the end. A module with more to clean up defines on_exit.
WORK="$(mktemp -d)"
on_exit() { :; }
finish() {
    local rc=$?
    on_exit || true
    if [[ $rc -ne 0 && ! -e "$WORK/said" ]]; then error "stopped early with code $rc, the lines above say why"; fi
    rm -rf "$WORK" || true
    exit "$rc"
}
trap finish EXIT

# refuse REASON: nothing was changed, and the program shows the reason.
refuse() { error "$1"; exit 3; }

as_root() { if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi; }

# as_owner FILE COMMAND...: sudo only where this user may not write.
as_owner() {
    local dir
    dir="$(dirname "$1")"
    shift
    if [[ -w "$dir" ]]; then "$@"; else as_root "$@"; fi
}

# open_record ID: every item calls it before its first change. The file appears with the first line.
open_record() {
    local id="${KICKSTART_ID:-$1}"
    [[ "$KICKSTART_STATE_DIR" == /* ]] || refuse "KICKSTART_STATE_DIR is not an absolute path. Nothing was changed."
    [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || refuse "KICKSTART_ID is not the name of an item. Nothing was changed."
    RECORD="$KICKSTART_STATE_DIR/items/$id"
    KEEP=()
    # A list of things to delete counts only when nobody else could have written it.
    if [[ -e "$RECORD" && ! -O "$RECORD" ]]; then
        refuse "$RECORD belongs to another user. Nothing was changed."
    fi
    # Set up by v1.12.0 or older: that uninstall knows its own traces, half a record would hide them.
    if [[ "$UPDATE" == true && ! -f "$RECORD" ]]; then RECORD=""; fi
}

# open_new_record ID: for items that v1.12.0 did not have, so there is no older uninstall to spare.
open_new_record() {
    local UPDATE=false
    open_record "$1"
}

has_record() { [[ -n "$RECORD" && -f "$RECORD" ]]; }

# close_record: after the last change. An empty record says that everything was here before.
close_record() {
    if [[ -n "$RECORD" ]]; then touch_state "$RECORD"; fi
}

# root's record is readable for "kickstart status", the user's is private.
touch_state() {
    local dirs=700 files=600
    if [[ $EUID -eq 0 && "$KICKSTART_STATE_DIR" == /var/* ]]; then dirs=755 files=644; fi
    if [[ ! -d "$KICKSTART_STATE_DIR/items" ]]; then
        (umask 022; mkdir -p "$KICKSTART_STATE_DIR/items")
        chmod "$dirs" "$KICKSTART_STATE_DIR" "$KICKSTART_STATE_DIR/items"
    fi
    [[ -f "$1" ]] || (umask 077; : >>"$1"; chmod "$files" "$1")
}

# recorded TYPE FIELD...: there is a line that starts with these fields.
recorded() {
    local want line
    has_record || return 1
    want="$(printf '%s\t' "$@")"
    while IFS= read -r line; do
        [[ "$line"$'\t' == "$want"* ]] && return 0
    done <"$RECORD"
    return 1
}

# record TYPE FIELD...: call it before the change. The first value of a file or a setting stays.
record() {
    local field
    [[ -n "$RECORD" ]] || return 0
    for field in "$@"; do
        [[ "$field" != *[$'\t\n']* ]] || { error "a name with a tab or a line break cannot be recorded, stopped before touching it"; exit 1; }
    done
    case "$1" in
        file | setting) if recorded "$1" "$2"; then return 0; fi ;;
        *) if recorded "$@"; then return 0; fi ;;
    esac
    touch_state "$RECORD"
    (IFS=$'\t'; printf '%s\n' "$*") >>"$RECORD"
}

# recorded_value WHAT: the setting from before kickstart.
recorded_value() { awk -F'\t' -v w="$1" '$1 == "setting" && $2 == w { print $3 }' "$RECORD"; }

file_sha256() {
    { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1" 2>/dev/null || true; } | cut -d' ' -f1
}

# file_id PATH: a link counts by where it points to, a folder by its files.
file_id() {
    if [[ -L "$1" ]]; then
        echo "link:$(readlink "$1")"
    elif [[ -d "$1" ]]; then
        echo "dir:$(cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort | cksum)"
    else
        file_sha256 "$1"
    fi
}

# note_written FILE [ID]: call it before writing content of kickstart's own.
note_written() {
    local id="${2:-}"
    has_record || return 0
    [[ -n "$id" ]] || id="$(file_id "$1")"
    touch_state "$WRITTEN"
    is_noted "$1" "$id" || printf '%s\t%s\n' "$id" "$1" >>"$WRITTEN"
}

is_noted() { [[ -f "$WRITTEN" ]] && grep -qxF -- "${2:-$(file_id "$1")}"$'\t'"$1" "$WRITTEN"; }

forget_written() {
    local rest
    [[ -f "$WRITTEN" ]] || return 0
    rest="$(FILE="$1" awk -F'\t' '$2 != ENVIRON["FILE"]' "$WRITTEN")"
    if [[ -n "$rest" ]]; then printf '%s\n' "$rest" >"$WRITTEN"; else rm -f "$WRITTEN"; fi
}

# is_ours FILE REF...: FILE is exactly what kickstart wrote.
is_ours() { is_noted "$1" || is_one_of "$@"; }

# is_one_of FILE REF...: REF is a shipped file or a sha256.
is_one_of() {
    local file="$1" ref sha
    shift
    [[ -f "$file" ]] || return 1
    sha="$(file_sha256 "$file")"
    for ref in "$@"; do
        [[ "$sha" == "$ref" ]] && return 0
        [[ -f "$ref" ]] && cmp -s "$file" "$ref" && return 0
    done
    return 1
}

dated_name() {
    local name
    name="$1.bak-$(date +%Y%m%d-%H%M%S)"
    while [[ -e "$name" ]]; do name="${name}x"; done
    echo "$name"
}

# move_aside PATH: for whatever may hold the user's own work; nothing is deleted.
move_aside() {
    local to
    [[ -e "$1" || -L "$1" ]] || return 0
    to="$(dated_name "$1")"
    as_owner "$1" mv "$1" "$to" || return 1
    remove "$1 moved aside to $to"
}

# keep_original FILE REF...: the first original stays in FILE.bak-kickstart; kickstart's own file
# never replaces it, a later edit gets a dated copy.
keep_original() {
    local file="$1" bak="$1.bak-kickstart" to
    shift
    [[ -f "$file" || -L "$file" ]] || return 0
    if is_ours "$file" "$@"; then return 0; fi
    if [[ ! -e "$bak" && ! -L "$bak" ]] && ! recorded file "$file" -; then
        # In two steps, so that a copy cut short is never taken for the original.
        as_owner "$file" cp -pP "$file" "$bak.new"
        as_owner "$file" mv "$bak.new" "$bak"
        echo "  backup: $bak"
    elif ! cmp -s "$file" "$bak"; then
        to="$(dated_name "$file")"
        as_owner "$file" cp -pP "$file" "$to"
        echo "  backup: $to"
    fi
}

# record_file FILE REF...: records it and keeps the user's own; call it before writing FILE.
record_file() {
    local file="$1" bak=-
    shift
    make_dir "$(dirname "$file")"
    # A copy of kickstart's own file, made by v1.11.0 on its second run, is nobody's original.
    if [[ -f "$file.bak-kickstart" ]] && is_ours "$file.bak-kickstart" "$@"; then as_owner "$file" rm -f "$file.bak-kickstart"; fi
    if [[ -f "$file.bak-kickstart" ]] || { [[ -f "$file" || -L "$file" ]] && ! is_ours "$file" "$@"; }; then bak="$file.bak-kickstart"; fi
    record file "$file" "$bak"
    keep_original "$file" "$@"
}

# put_file SOURCE FILE MODE [REF...]: the way every file of kickstart's gets to its place.
put_file() {
    local src="$1" file="$2" mode="$3"
    shift 3
    record_file "$file" "$src" "$@"
    note_written "$file" "$(file_sha256 "$src")"
    # The user's link goes, not what it points to.
    if [[ -L "$file" ]]; then as_owner "$file" rm -f "$file"; fi
    # "install" is a message helper in this file, env finds the real one.
    as_owner "$file" env install -m "$mode" "$src" "$file"
}

# put_own SOURCE FILE MODE: for a name that only kickstart uses. Without a record, what is there
# comes from an earlier release and is nobody's original.
put_own() {
    if [[ -z "$RECORD" ]]; then
        make_dir "$(dirname "$2")"
        as_owner "$2" env install -m "$3" "$1" "$2"
        return
    fi
    if ! recorded file "$2"; then
        make_dir "$(dirname "$2")"
        record file "$2" -
        if [[ -e "$2" ]]; then note_written "$2"; fi
    fi
    put_file "$@"
}

# put_bin SOURCE FILE: a program. An update without a record replaces what v1.12.0 installed.
put_bin() {
    if [[ -n "$RECORD" ]]; then put_file "$1" "$2" 755; else put_own "$1" "$2" 755; fi
}

# put_link TARGET LINK
put_link() {
    if [[ -n "$RECORD" ]]; then record_file "$2"; fi
    note_written "$2" "link:$1"
    as_owner "$2" ln -sfn "$1" "$2"
}

# make_dir DIR: records each folder that is missing on the way there.
make_dir() {
    [[ -d "$1" ]] && return 0
    make_dir "$(dirname "$1")"
    record dir "$1"
    if [[ -w "$(dirname "$1")" ]]; then mkdir "$1"; else as_root mkdir -m 755 "$1"; fi
}

# record_tree DIR: for a whole folder that kickstart puts there, such as a clone.
record_tree() {
    make_dir "$(dirname "$1")"
    record dir "$1"
}

# drop_tree DIR: takes it back with all that is in it, so only for one no user works in.
drop_tree() {
    if ! recorded dir "$1" || [[ ! -d "$1" ]]; then return 0; fi
    remove "removing $1"
    as_owner "$1" rm -rf "$1"
}

# save_edited FILE BASE: a list of the user's inside such a folder outlives it as BASE.bak-<date>.
save_edited() {
    local to
    if [[ ! -f "$1" ]] || is_noted "$1"; then return 0; fi
    to="$(dated_name "$2")"
    as_owner "$2" cp -p "$1" "$to"
    remove "your changes in $1 are kept in $to"
}

# edit_ours FILE COMMAND...: a command of kickstart's that edits FILE does not make it the user's.
edit_ours() {
    local file="$1" ours=false rc=0
    shift
    if is_noted "$file"; then ours=true; fi
    "$@" || rc=$?
    if [[ "$ours" == true ]]; then note_written "$file"; fi
    return "$rc"
}

# rewrite FILE NEW: the content only, FILE may be a link into the user's dotfiles.
rewrite() { edit_ours "$1" write_into "$1" "$2"; }
write_into() { if [[ -w "$1" ]]; then cat "$2" >"$1"; else as_root tee "$1" <"$2" >/dev/null; fi; }

# add_line FILE TEXT: at the end of a file that is there already; one that has the line keeps it.
add_line() {
    local new
    if grep -qxF -- "$2" "$1"; then return 0; fi
    record line "$1" "$2"
    new="$(mktemp)"
    { cat "$1"; [[ -z "$(tail -c1 "$1")" ]] || echo; printf '%s\n' "$2"; } >"$new"
    rewrite "$1" "$new"
    rm -f "$new"
}

# drop_line FILE TEXT: takes out the last such line, nothing else.
drop_line() {
    local new
    grep -qxF -- "$2" "$1" 2>/dev/null || return 0
    new="$(mktemp)"
    TEXT="$2" awk '{ l[NR] = $0 } $0 == ENVIRON["TEXT"] { hit = NR } END { for (i = 1; i <= NR; i++) if (i != hit) print l[i] }' "$1" >"$new"
    rewrite "$1" "$new" || return 1
    rm -f "$new"
}

# restore_original FILE REF...: put the original back; fails when there is none.
restore_original() {
    local file="$1" bak="$1.bak-kickstart"
    shift
    [[ -f "$bak" ]] || return 1
    if is_ours "$bak" "$@"; then
        as_owner "$file" rm -f "$bak"
        return 1
    fi
    if [[ -f "$file" ]] && ! is_ours "$file" "$@" && ! cmp -s "$file" "$bak"; then
        move_aside "$file"
    fi
    as_owner "$file" mv "$bak" "$file"
    remove "$file: your original is back"
}

# remove_ours FILE REF...: restore the original, or delete the file when it is only kickstart's.
remove_ours() {
    local file="$1"
    [[ -f "$file" || -f "$file.bak-kickstart" ]] || return 0
    if restore_original "$@"; then return 0; fi
    [[ -f "$file" ]] || return 0
    if is_ours "$@"; then
        as_owner "$file" rm -f "$file"
        remove "$file removed"
    else
        skip "$file is not the file kickstart wrote, left as it is"
    fi
}

# ── Uninstall by the record ───────────────────────────────────────────────────
# undo_setting WHAT OLD: a module that records settings brings its own.
undo_setting() { error "nothing here can set $1 back to $2"; return 1; }

# KEEP: files and packages that uninstall leaves, because the user works with them by now.
KEEP=()
is_kept() {
    local k
    for k in ${KEEP[@]+"${KEEP[@]}"}; do [[ "$k" == "$1" ]] && return 0; done
    return 1
}

undo_file() {
    local file="$1" bak="$2" heir
    if is_kept "$file"; then
        skip "$file has changes of your own, left as it is"
    elif heir="$(file_in_other_record "$file")"; then
        echo "  $file stays, another item of kickstart uses it"
        # That one takes it back later, also when it has only added a line so far.
        RECORD="$heir" record file "$file" "$bak"
        return 0
    elif [[ "$bak" != - ]]; then
        # The copy comes before the change, so without one FILE is still the user's.
        if [[ -e "$bak" || -L "$bak" ]]; then
            if ! is_ours "$file" && ! cmp -s "$file" "$bak"; then move_aside "$file" || return 1; fi
            # mv would put the copy inside a folder that is still there.
            if [[ -d "$file" ]]; then as_owner "$file" rm -rf "$file" || return 1; fi
            as_owner "$file" mv "$bak" "$file" || return 1
            remove "$file: your original is back"
        fi
    elif [[ -e "$file" || -L "$file" ]]; then
        if is_ours "$file"; then
            as_owner "$file" rm -rf "$file" || return 1
            remove "$file removed"
        else
            move_aside "$file" || return 1
        fi
    fi
    forget_written "$file"
}

# undo_recorded: takes back every line, the last change first, and then drops the record.
# What fails stays recorded, so that uninstall can be run again.
undo_recorded() {
    local type a b failed=false
    has_record || return 0
    [[ -s "$RECORD" ]] || skip "it was on this machine before kickstart, left as it is"
    while IFS=$'\t' read -r type a b <&3; do
        case "$type" in
            file) undo_file "$a" "$b" || failed=true ;;
            line) drop_line "$a" "$b" || failed=true ;;
            unit) as_root systemctl disable --now "$a" 2>/dev/null || true ;;
            dir) as_owner "$a" rmdir "$a" 2>/dev/null || true ;;
            setting) undo_setting "$a" "$b" || failed=true ;;
        esac
    done 3< <(awk '{ l[NR] = $0 } END { for (i = NR; i; i--) print l[i] }' "$RECORD")
    # Last, a setting may need its program; and together, or apt would refuse one that another needs.
    undo_packages || failed=true
    if [[ "$failed" == true ]]; then
        error "not everything could be taken back; what is left is in $RECORD, so uninstall can be run again"
        return 1
    fi
    rm -f "$RECORD"
    rmdir "$KICKSTART_STATE_DIR/items" "$KICKSTART_STATE_DIR" 2>/dev/null || true
}

# ── GNOME settings ────────────────────────────────────────────────────────────
# need_schemas NAME SCHEMA...: a machine without that program has nothing to set.
need_schemas() {
    local name="$1" schema
    shift
    for schema in "$@"; do
        gsettings list-keys "$schema" &>/dev/null || refuse "$name is not on this machine. Nothing was changed."
    done
}

# apply_gsettings "SCHEMA KEY VALUE"...: records the values from before. When all of them are
# kickstart's already, a release that kept no record set them, and the old ones are not known.
apply_gsettings() {
    local s schema key value now same=0 known=true
    if ! has_record; then
        for s in "$@"; do
            read -r schema key value <<<"$s"
            if [[ "$(gsettings get "$schema" "$key")" == "$value" ]]; then same=$((same + 1)); fi
        done
        if [[ "$same" == "$#" ]]; then known=false; fi
    fi
    for s in "$@"; do
        read -r schema key value <<<"$s"
        now="$(gsettings get "$schema" "$key")"
        if [[ "$known" == false ]]; then now=unknown; fi
        record setting "$schema $key" "$now"
        gsettings set "$schema" "$key" "$value"
    done
}

# undo_gsetting "SCHEMA KEY" OLD "SCHEMA KEY VALUE"...: for an unknown one the system's default,
# unless the user has changed it since.
undo_gsetting() {
    local schema key s old="$2"
    read -r schema key <<<"$1"
    if [[ "$old" != unknown ]]; then
        gsettings set "$schema" "$key" "$old" || return 1
        echo "  $key: $old"
        return 0
    fi
    shift 2
    for s in "$@"; do
        [[ "$s" == "$schema $key $(gsettings get "$schema" "$key")" ]] || continue
        gsettings reset "$schema" "$key" || return 1
        echo "  $key: default of the system"
    done
}

# ── The user's shell files ────────────────────────────────────────────────────
ZSHRC_TEMPLATE="$(dirname "${BASH_SOURCE[0]}")/shell/zshrc.template"
# Templates of earlier releases, so that they are not taken for the user's own file.
ZSHRC_REFS=(
    "$ZSHRC_TEMPLATE"
    40798b2c5f97c92832d5ac2f5741e8bbc1a6eb685f1fdcced7c0437be91c33ff
    50e72d3b5db55ce39ba7c47d7175ea57ed63053766c3352c96fc7aeafc32b1fd
    706ab7ac21edac2a795b19894d1f9860ed1abc166a7716ee861bace65a104f48
)
# The lines that fzf and zoxide add to a ~/.zshrc that lacks them; the template has them too.
FZF_LINE='[ -f ~/.fzf.zsh ] && source ~/.fzf.zsh'
ZOXIDE_LINE='if command -v zoxide >/dev/null; then eval "$(zoxide init zsh)"; fi'

# edit_rc FILE PERL: writes into the file, it may be a link into the user's dotfiles.
edit_rc() {
    local new
    [[ -f "$1" ]] || return 0
    new="$(mktemp)"
    perl -0pe "$2" "$1" >"$new"
    if ! cmp -s "$1" "$new"; then rewrite "$1" "$new"; fi
    rm -f "$new"
}

# rc_line FILE TEXT: adds it to the file a new shell reads.
rc_line() {
    if [[ ! -e "$1" ]]; then
        : >"$WORK/empty"
        put_file "$WORK/empty" "$1" 644
    fi
    add_line "$1" "$2"
}

# keep_edited FILE: with changes of the user's it stays in its place, a shell or git needs it there.
keep_edited() { if [[ -f "$1" ]] && ! is_noted "$1"; then KEEP+=("$1"); fi; }

# guard_zshrc PERL: edit_rc for ~/.zshrc on uninstall, with one dated copy and a word about it.
ZSHRC_COPY=""
ZSHRC_OURS=false
guard_zshrc() {
    local before
    [[ -f "$HOME/.zshrc" ]] || return 0
    before="$(file_sha256 "$HOME/.zshrc")"
    if [[ -z "$ZSHRC_COPY" ]]; then
        ZSHRC_COPY="$(dated_name "$HOME/.zshrc")"
        cp -p "$HOME/.zshrc" "$ZSHRC_COPY"
        if is_ours "$HOME/.zshrc" "${ZSHRC_REFS[@]}"; then ZSHRC_OURS=true; fi
        # Only a template: a file with nothing but fzf's line is kickstart's too, and has to stay that.
        if is_one_of "$HOME/.zshrc" "${ZSHRC_REFS[@]}"; then
            edit_ours "$HOME/.zshrc" cp "$ZSHRC_TEMPLATE" "$HOME/.zshrc"
        fi
    fi
    edit_rc "$HOME/.zshrc" "$1"
    if [[ "$(file_sha256 "$HOME/.zshrc")" != "$before" ]]; then
        echo "  ~/.zshrc no longer needs it"
    fi
}
# Copies that turned out to be the same, or kickstart's own file, are not kept.
finish_zshrc() {
    [[ -n "$ZSHRC_COPY" ]] || return 0
    if [[ "$ZSHRC_OURS" == true ]] || cmp -s "$ZSHRC_COPY" "$HOME/.zshrc"; then
        rm -f "$ZSHRC_COPY"
    else
        echo "  your ~/.zshrc before this: $ZSHRC_COPY"
    fi
}

# keep_template SOURCE [NAME]: prints a path that is still there after the menu has closed.
keep_template() {
    local to
    to="$KICKSTART_DATA/${2:-$(basename "$1")}"
    mkdir -p "$KICKSTART_DATA"
    cp "$1" "$to"
    echo "$to"
}

drop_template() {
    rm -f "$KICKSTART_DATA/$1"
    rmdir "$KICKSTART_DATA" 2>/dev/null || true
}

# ── Packages and downloads ────────────────────────────────────────────────────
apt_installed() { [[ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" == "installed" ]]; }

# other_record MANAGER NAME: prints the record of another item that has this package too.
other_record() {
    local f
    for f in "$KICKSTART_STATE_DIR"/items/* /var/lib/kickstart/items/*; do
        [[ "$f" != "$RECORD" && -f "$f" ]] || continue
        if grep -qxF "package"$'\t'"$1"$'\t'"$2" "$f" 2>/dev/null; then echo "$f"; return 0; fi
    done
    return 1
}

# file_in_other_record FILE: prints the record of another item that wrote FILE, or a line in it.
file_in_other_record() {
    local f
    for f in "$KICKSTART_STATE_DIR"/items/*; do
        [[ "$f" != "$RECORD" && -f "$f" ]] || continue
        if FILE="$1" awk -F'\t' '($1 == "file" || $1 == "line") && $2 == ENVIRON["FILE"] { hit = 1 } END { exit !hit }' "$f"; then
            echo "$f"
            return 0
        fi
    done
    return 1
}

# apt_get ARGS...: apt's own words stay, and the summary gets one line.
apt_get() { as_root apt-get "$@" || { error "apt-get $* failed, see the lines above"; return 1; }; }

# apt_install NAME|FILE.deb...: records what is new, dependencies too, as apt itself plans it.
# What Ubuntu cannot run without is not recorded, apt would refuse to remove it.
apt_install() {
    local p plan new vital
    apt_get update -qq
    for p in "$@"; do
        if apt_installed "$p" && other_record apt "$p" >/dev/null; then record package apt "$p"; fi
    done
    if ! plan="$(apt-get -s install -y "$@" 2>&1)"; then
        echo "$plan" >&2
        error "apt cannot install $*, see the lines above"
        return 1
    fi
    new="$(awk '$1 == "Inst" && $3 !~ /^\[/ { print $2 }' <<<"$plan")"
    vital="$(xargs apt-cache show --no-all-versions <<<"$new" 2>/dev/null \
        | awk '$1 == "Package:" { p = $2 } /^(Essential|Protected|Important): yes/ { print p }')" || true
    for p in $new; do
        grep -qxF -- "$p" <<<"$vital" || record package apt "$p"
    done
    apt_get install -y "$@"
}

# brew_install brew|cask NAME...
brew_install() {
    local kind="$1" p flag=()
    shift
    ensure_brew
    [[ "$kind" == brew ]] || flag=(--cask)
    for p in "$@"; do
        if ! brew list ${flag[@]+"${flag[@]}"} "$p" &>/dev/null || other_record "$kind" "$p" >/dev/null; then record package "$kind" "$p"; fi
    done
    brew install ${flag[@]+"${flag[@]}"} "$@" || { error "brew could not install $*"; return 1; }
}

pkg_install() { if is_macos; then brew_install brew "$@"; else apt_install "$@"; fi; }
cask_install() { brew_install cask "$@"; }

# would_go PACKAGE...: everything apt would remove with them; "Ubuntu" when apt refuses because
# the system needs one. An apt that is broken altogether has to fail at the removal, not here.
would_go() {
    local plan
    plan="$(apt-get -s -y remove "$@" 2>/dev/null)" || { if apt-get -s check &>/dev/null; then echo Ubuntu; fi; return 0; }
    awk '$1 == "Remv" { print $2 }' <<<"$plan"
}

# undo_packages: the recorded ones, except what another item uses or something else needs.
undo_packages() {
    local kind name p others needed mine=() stay go
    while IFS=$'\t' read -r _ kind name <&4; do
        if other_record "$kind" "$name" >/dev/null; then
            echo "  $name stays, another item of kickstart uses it"
        elif is_kept "$name"; then
            echo "  $name stays, it is in use"
        elif [[ "$kind" == brew ]]; then
            brew_remove "$name" || return 1
        elif [[ "$kind" == cask ]]; then
            brew_remove "$name" --cask || return 1
        elif apt_installed "$name"; then
            mine+=("$name")
        fi
    done 4< <(grep '^package' "$RECORD")
    # apt would also take whatever was put on top of them since, and that is not kickstart's.
    while [[ ${#mine[@]} -gt 0 ]]; do
        others="$(would_go "${mine[@]}" | grep -vxF -f <(printf '%s\n' "${mine[@]}") | xargs)" || true
        [[ -n "$others" ]] || break
        needed="$(needed_by "$others")"
        stay=() go=()
        for p in "${mine[@]}"; do
            if grep -qxF -- "$p" <<<"$needed"; then stay+=("$p"); else go+=("$p"); fi
        done
        # No dependency explains it, so nothing is forced.
        if [[ ${#stay[@]} -eq 0 ]]; then stay=("${mine[@]}") go=(); fi
        echo "  stays, needed by $others: ${stay[*]}"
        hand_over "$others" "${stay[@]}"
        mine=(${go[@]+"${go[@]}"})
    done
    [[ ${#mine[@]} -gt 0 ]] || return 0
    remove "removing ${mine[*]}"
    apt_get remove -y "${mine[@]}"
}

# needed_by "PACKAGE...": they and all that they depend on, one per line; "Ubuntu" is what the system
# cannot run without. A dependency can name a package, or something that other packages provide.
needed_by() {
    dpkg-query -W -f='${db:Status-Status}\t${Package}\t${Pre-Depends}, ${Depends}\t${Provides}\t${Essential}${Protected}${Important}\n' \
        | awk -F'\t' -v want="$1" '
            function name(s) { sub(/^ +/, "", s); sub(/[ :(].*/, "", s); return s }
            $1 != "installed" { next }
            {
                deps[$2] = $3
                if ($5 ~ /yes/) vital = vital " " $2
                k = split($4, p, ",")
                for (i = 1; i <= k; i++) by[name(p[i])] = by[name(p[i])] " " $2
            }
            END {
                n = split(want == "Ubuntu" ? vital : want, todo, " ")
                for (i = 1; i <= n; i++) {
                    if (seen[todo[i]]++) continue
                    print todo[i]
                    groups = split(deps[todo[i]], group, ",")
                    for (g = 1; g <= groups; g++) {
                        real = 0
                        k = split(group[g], alt, "|")
                        for (a = 1; a <= k; a++) if (name(alt[a]) in deps) { todo[++n] = name(alt[a]); real = 1 }
                        for (a = 1; a <= k && !real; a++) {
                            m = split(by[name(alt[a])], p, " ")
                            for (b = 1; b <= m; b++) todo[++n] = p[b]
                        }
                    }
                }
            }'
}

# hand_over "OTHERS" PACKAGE...: they stay because of another item, so that one takes them back later.
hand_over() {
    local q heir others="$1"
    shift
    for q in $others; do
        heir="$(other_record apt "$q")" || continue
        printf 'package\tapt\t%s\n' "$@" | as_owner "$heir" tee -a "$heir" >/dev/null
        return 0
    done
}

# ensure_cmd COMMAND...: installs the package of the same name where the command is missing.
ensure_cmd() {
    local c kind=apt missing=()
    if is_macos; then kind=brew; fi
    for c in "$@"; do
        if ! command -v "$c" &>/dev/null; then
            missing+=("$c")
        elif other_record "$kind" "$c" >/dev/null; then
            record package "$kind" "$c"
        fi
    done
    [[ ${#missing[@]} -eq 0 ]] && return 0
    install "installing ${missing[*]}"
    pkg_install "${missing[@]}"
}

# pkg_upgrade NAME [--cask]: an error stays an error; the package manager says "newest" itself.
pkg_upgrade() {
    local name="$1"
    shift
    if is_macos; then
        brew upgrade "$@" "$name" || { error "brew could not update $name"; return 1; }
    else
        sudo apt-get update -qq || { error "apt could not refresh its package lists"; return 1; }
        sudo apt-get install --only-upgrade -y "$name" || { error "apt could not update $name"; return 1; }
    fi
}

# from_packages NAME [--cask]: the package manager has it, so it can update it.
from_packages() {
    local name="$1"
    shift
    if is_macos; then brew list "$@" "$name" &>/dev/null; else apt_installed "$name"; fi
}

# apt_remove PACKAGE...: removes the installed ones and says so when apt fails.
apt_remove() {
    local p installed=()
    for p in "$@"; do
        [[ "$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null)" == "installed" ]] && installed+=("$p")
    done
    [[ ${#installed[@]} -eq 0 ]] && return 0
    sudo apt-get remove -y "${installed[@]}" || { error "apt could not remove ${installed[*]}"; return 1; }
}

# brew_remove NAME [--cask]
brew_remove() {
    local name="$1"
    shift
    if brew list "$@" "$name" &>/dev/null; then
        brew uninstall "$@" "$name" || { error "brew could not remove $name"; return 1; }
    else
        skip "$name was not installed by Homebrew, left as it is"
    fi
}

# machine_arch: amd64, arm64, or what uname says.
machine_arch() {
    case "$(uname -m)" in
        x86_64 | amd64)  echo "amd64" ;;
        aarch64 | arm64) echo "arm64" ;;
        *)               uname -m ;;
    esac
}

# need_arch NAME ARCH...: stops before anything is changed on a machine the project has no build for.
need_arch() {
    local name="$1" arch a
    shift
    arch="$(machine_arch)"
    for a in "$@"; do [[ "$a" == "$arch" ]] && return 0; done
    if [[ "$arch" == arm* ]]; then
        refuse "$name has no ARM build. Nothing was changed."
    else
        refuse "$name has no build for $arch. Nothing was changed."
    fi
}

# github_latest OWNER/REPO: the tag of the latest release.
github_latest() {
    local tag
    tag="$(curl -fsSI --max-time 30 --retry 3 "https://github.com/$1/releases/latest" 2>/dev/null \
        | tr -d '\r' | sed -n 's|^[Ll]ocation: .*/tag/||p')" || tag=""
    if [[ -z "$tag" ]]; then
        error "could not determine latest version of $1 (see https://github.com/$1/releases)"
        return 1
    fi
    echo "$tag"
}

# check_sha256 FILE SUM: SUM comes from the project; an empty one is a failure too.
check_sha256() {
    if [[ -n "$2" && "$(file_sha256 "$1")" == "$2" ]]; then
        echo "  checksum ok"
        return 0
    fi
    error "the checksum of $(basename "$1") does not match what the project published. Not installed."
    return 1
}

# fetch URL: to stdout. Only for what is checked afterwards.
fetch() { curl -fsSL --connect-timeout 30 --retry 2 "$1" || { error "could not download $1"; return 1; }; }

# download URL FILE SUM: how every program gets here. SUM is the one the project publishes.
download() {
    if [[ ! "$3" =~ ^[0-9a-f]{64}$ ]]; then
        error "found no checksum for $(basename "$1"). Not installed."
        return 1
    fi
    echo "  downloading: $1"
    fetch "$1" >"$2" || return 1
    check_sha256 "$2" "$3"
}

# github_download OWNER/REPO TAG FILE [SUMS]: into $WORK, checked with the project's list SUMS, or
# with the checksum GitHub shows where the project has no list.
github_download() {
    local base="https://github.com/$1/releases/download/$2" sum
    if [[ -n "${4:-}" ]]; then
        sum="$(fetch "$base/$4" | tr -d '\r' | awk -v f="$3" 'NF == 1 || $2 == f || $2 == "*" f { print $1 }')" || return 1
    else
        sum="$(github_digest "$1" "$2" "$3")"
    fi
    download "$base/$3" "$WORK/$3" "$sum"
}

# github_digest OWNER/REPO TAG FILE: the API answers 60 times an hour, the page behind it always.
github_digest() {
    local sum
    sum="$(curl -fsSL --max-time 30 "https://api.github.com/repos/$1/releases/tags/$2" 2>/dev/null \
        | awk -F'"' -v f="$3" '$2 == "name" { n = $4 } $2 == "digest" && n == f { sub(/^sha256:/, "", $4); print $4 }')" || sum=""
    if [[ -z "$sum" ]]; then
        sum="$(curl -fsSL --max-time 30 "https://github.com/$1/releases/expanded_assets/$2" 2>/dev/null \
            | tr '<' '\n' | grep -F "digest for $3\"" | sed -n 's/.* value="sha256:\([0-9a-f]*\)".*/\1/p')" || sum=""
    fi
    echo "$sum"
}

# signing_key URL FILE FINGERPRINT...: these keys and no others get into FILE. apt checks every
# package against them, so the address alone cannot bring in another key.
signing_key() {
    local url="$1" file="$2" armor=()
    shift 2
    ensure_cmd curl gpg
    if [[ "$file" == *.asc ]]; then armor=(--armor); fi
    (umask 077; mkdir -p "$WORK/gnupg")
    fetch "$url" >"$WORK/key" || return 1
    gpg --homedir "$WORK/gnupg" --batch --quiet --import "$WORK/key" 2>/dev/null || true
    gpg --homedir "$WORK/gnupg" --batch --quiet ${armor[@]+"${armor[@]}"} --export "$@" >"$WORK/keyring" 2>/dev/null || true
    if [[ ! -s "$WORK/keyring" ]]; then
        error "the signing key at $url is not the one kickstart knows. Not installed."
        return 1
    fi
    if [[ "$file" == "$WORK"/* ]]; then mv "$WORK/keyring" "$file"; else put_file "$WORK/keyring" "$file" 644; fi
}

# apt_source URL SUITE KEYRING ARCH: one of apt's own files, for packages signed by that key.
apt_source() { printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: main\nArchitectures: %s\nSigned-By: %s\n' "$1" "$2" "$4" "$3"; }

# checkout_tag OWNER/REPO TAG DIR: a clone at a release. git checks what it gets by its hashes.
checkout_tag() {
    refuse_own_edits "$3"
    git init -q "$3"
    git -C "$3" remote add origin "https://github.com/$1.git" 2>/dev/null || true
    git -C "$3" fetch -q --depth=1 "https://github.com/$1.git" "refs/tags/$2"
    git -C "$3" checkout -q -f FETCH_HEAD
}

# ── Webhook: whoever has the address can post to the channel, so it is never printed ──────────
# The program sends it on stdin: sudo writes the variables it passes on into the system log.
if [[ "${KICKSTART_WEBHOOK:-}" == - ]]; then IFS= read -r KICKSTART_WEBHOOK || true; fi

# read_webhook STORED [ADDRESS]: from the program, by hand as an argument, or from the last setup.
read_webhook() {
    WEBHOOK_URL="${KICKSTART_WEBHOOK:-${2:-}}"
    unset KICKSTART_WEBHOOK
    if [[ -n "$WEBHOOK_URL" ]]; then
        [[ "$WEBHOOK_URL" =~ ^https://[A-Za-z0-9._~:/?\#%@\&=+-]+$ ]] \
            || refuse "the webhook address has to start with https:// and may have only letters, digits and . _ ~ : / ? # % @ & = + - in it. Nothing was changed."
    elif [[ -f "$1" ]]; then
        WEBHOOK_URL="$(cat "$1")"
    fi
    [[ -n "$WEBHOOK_URL" ]] || refuse "a webhook address is needed: sudo $0 <address>. Nothing was changed."
}

save_webhook() {
    command install -m 600 /dev/null "$1"
    printf '%s\n' "$WEBHOOK_URL" >"$1"
}

# test_webhook JSON: curl reads the address from a file, "ps" shows its arguments to everyone.
test_webhook() {
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -X POST -H 'Content-Type: application/json' \
        -K <(printf 'url = "%s"\n' "$WEBHOOK_URL") -d "$1")" || true
    if [[ "$code" == 200 ]]; then
        echo "  webhook test: OK (HTTP $code)"
    else
        echo "  webhook test: FAILED (HTTP $code) -- everything is in place, but check the address"
    fi
}

# github_https: public repositories are cloned over https even where the user's git config sends
# GitHub addresses to SSH. git takes the longest match, so these win over "https://github.com/".
github_https() {
    local owner i=0
    for owner in ohmyzsh zsh-users junegunn nvm-sh LazyVim; do
        export "GIT_CONFIG_KEY_$i=url.https://github.com/$owner/.insteadOf"
        export "GIT_CONFIG_VALUE_$i=https://github.com/$owner/"
        i=$((i + 1))
    done
    export GIT_CONFIG_COUNT="$i"
}

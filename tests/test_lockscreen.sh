#!/bin/bash
# Screen lock policy (docs/lockscreen.md): static checks on the i3 config and,
# when i3 is installed, a real `i3 -C` validation. Nothing is started: i3 -C
# only parses the file and never talks to a running i3.

. "$(dirname "$0")/lib/assert.sh"

CONF="$T_REPO/.config/i3/config"
code=$(grep -v '^[[:space:]]*#' "$CONF")

# ------------------------------------------------------ idle lock (xss-lock) ---
xss=$(printf '%s\n' "$code" | grep -E '(^|[[:space:]])xss-lock([[:space:]]|$)' || true)
assert_eq 1 "$(printf '%s\n' "$xss" | grep -c . || true)" "exactly one xss-lock line in the i3 config"
assert_eq "exec --no-startup-id xss-lock --ignore-sleep -- betterlockscreen -l dim" "$xss" \
    "xss-lock starts betterlockscreen -l dim once per session (exec) and ignores sleep"
assert_not_contains "$code" "transfer-sleep-lock" "xss-lock does not lock before sleep (betterlockscreen@.service does)"

# The locker must be betterlockscreen everywhere: a bare i3lock has no custom
# screen and no duplicate-lock check.
assert_eq "" "$(printf '%s\n' "$code" | grep -nE '(^|[^-[:alnum:]])i3lock([^-[:alnum:]]|$)' || true)" \
    "i3 never calls i3lock directly"

# ---------------------------------------------------------- manual lock ---
manual='bindsym $mod+Shift+comma exec betterlockscreen -l dim'
assert_eq 1 "$(printf '%s\n' "$code" | grep -cxF -- "$manual" || true)" "manual lock binding preserved"
assert_eq "${xss##* -l }" "${manual##* -l }" "idle and manual lock use the same effect"
assert_eq 1 "$(printf '%s\n' "$code" | grep -cxF -- 'bindsym $mod+Shift+period exec systemctl suspend' || true)" \
    "suspend binding preserved (the lock on suspend comes from betterlockscreen@.service)"

# ------------------------------------------------------------- timers ---
# The idle timeout and DPMS stay at the X server defaults: no dotfile sets them.
timers=$(grep -rnIE --exclude-dir=.git --exclude-dir=docs --exclude-dir=tests \
    '(^|[^[:alnum:]_-])xset[[:space:]]+(s|dpms|[-+]dpms)([[:space:]]|$)' "$T_REPO" || true)
assert_eq "" "$timers" "no xset in the dotfiles: screen saver and DPMS timers unchanged"

# --------------------------------------------------------- i3 -C check ---
if command -v i3 >/dev/null 2>&1; then
    t_sandbox
    out=$(i3 -C -c "$CONF" 2>&1); rc=$?
    assert_eq 0 "$rc" "i3 -C accepts the i3 config"
    assert_not_contains "$out" "ERROR" "i3 -C reports no error"

    # Sanity: the check really fails on an invalid directive.
    cp "$CONF" "$T_TMP/broken"
    printf 'this_is_not_an_i3_directive 1\n' >> "$T_TMP/broken"
    out=$(i3 -C -c "$T_TMP/broken" 2>&1); rc=$?
    assert_eq 1 "$rc" "sanity: i3 -C rejects an invalid directive"
    assert_contains "$out" "this_is_not_an_i3_directive" "sanity: i3 -C names the invalid line"
else
    printf '  skip i3 not installed: i3 -C not run\n'
fi

t_done

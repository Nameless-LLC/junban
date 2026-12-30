#!/usr/bin/env bash
# Runs against a throwaway tmux server; never touches yours.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/scripts"
# Two halves, side by side: each gets its own tmux server and HOME, and both
# start from a fresh server anyway. JUNBAN_TEST_PART=A, B or all runs one way.
if [ -z "${JUNBAN_TEST_PART:-}" ]; then
  out=$(mktemp -d)
  JUNBAN_TEST_PART=A bash "$0" > "$out/A" 2>&1 & a=$!
  JUNBAN_TEST_PART=B bash "$0" > "$out/B" 2>&1 & b=$!
  wait "$a"; wait "$b"
  grep -hv '^[0-9]* passed, [0-9]* failed$' "$out/A" "$out/B"
  cat "$out/A" "$out/B" | awk '/^[0-9]+ passed, [0-9]+ failed$/ { p += $1; f += $3; n++ }
    END { if (n != 2) { print "a test half did not finish"; exit 1 }
          printf "%d passed, %d failed\n", p, f; exit f > 0 }'
  r=$?; rm -rf "$out"; exit "$r"
fi
half() { [ "$JUNBAN_TEST_PART" = "$1" ] || [ "$JUNBAN_TEST_PART" = all ]; }
WORK=$(mktemp -d)
trap 'tmux kill-server 2>/dev/null; rm -rf "$WORK"' EXIT
unset TMUX TMUX_PANE XDG_CONFIG_HOME XDG_STATE_HOME CLAUDE_CODE_ENTRYPOINT
export TMUX_TMPDIR="$WORK" HOME="$WORK/home" LANG=C.UTF-8
mkdir -p "$HOME/.claude/sessions" "$HOME/.claude/plugins"
cd "$WORK" || exit 1   # not inside a git repo, or every test window would share one tree

pass=0; fail=0
ok()   { pass=$((pass + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { fail=$((fail + 1)); printf '  \033[31m✗\033[0m %s\n      got: %s\n' "$1" "$2"; }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "'$2' (want '$3')"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "$2" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1" "$2" ;; *) ok "$1" ;; esac; }

# No test may update the checkout it runs from: the updates section points
# update.sh at a throwaway clone instead.
export JUNBAN_NO_UPDATE=1
printf "set -g base-index 1\n" > "$WORK/tmux.conf"
tmux -f "$WORK/tmux.conf" new -d -s s -n one -x 160 -y 40
tmux new-window -d -t s:2 -n two
tmux new-window -d -t s:3 -n three
p1=$(tmux display -p -t s:1 '#{pane_id}'); p2=$(tmux display -p -t s:2 '#{pane_id}'); p3=$(tmux display -p -t s:3 '#{pane_id}')
st()  { TMUX_PANE=$1 bash "$S/state.sh" "$2" <<<"${3:-}"; }
get() { tmux display -p -t "$1" "#{$2}"; }
plain() { bash "$S/hints.sh" "$@" | sed 's/#\[[^]]*\]//g'; }
# soon TARGET OPTION WANT — the option once it reads WANT (async hooks), or after 5 s.
soon() { local v _; for _ in $(seq 100); do v=$(get "$1" "$2"); [ "$v" = "$3" ] && break; sleep 0.05; done; printf '%s' "$v"; }

if half A; then
echo "plugin"
bash "$ROOT/junban.tmux"
eq  "three status rows by default"  "$(tmux show -gv status)" "3"
# list-keys with a key argument prints nothing on tmux 3.7, so search the table
has "Alt+a bound"                   "$(tmux list-keys -T root | grep -F ' M-a ')" "jump.sh"
has "prefix a bound"                "$(tmux list-keys -T prefix | grep -E ' a +run-shell')" "jump.sh"
has "Alt+, opens the settings"     "$(tmux list-keys -T root | grep -F ' M-, ')" "settings.sh"
eq  "Alt+g left free by default"    "$(tmux list-keys -T root | grep -cF ' M-g ')" "0"
tmux bind -n M-g display-popup -E "tmux new -A -s scratch"; bash "$ROOT/junban.tmux"
eq  "…an old Alt+g is cleared on reload" "$(tmux list-keys -T root | grep -cF ' M-g ')" "0"
tmux bind -n M-g display-message mine; bash "$ROOT/junban.tmux"
eq  "…but not one of your own"      "$(tmux list-keys -T root | grep -cF ' M-g ')" "1"
tmux unbind -n M-g
has "…prefix g still opens the shell" "$(tmux list-keys -T prefix | grep -E ' g +display-popup')" "scratch"
has "Alt+w asks before closing"     "$(tmux list-keys -T root | grep -F ' M-w ')" "confirm-before"
has "…naming the window"            "$(tmux list-keys -T root | grep -F ' M-w ')" "#W"
tmux set -g @junban-guide off; bash "$ROOT/junban.tmux"
has "…with the guide rows off too"   "$(tmux list-keys -T root | grep -F ' M-w ')" "#W"
tmux set -gu @junban-guide; bash "$ROOT/junban.tmux"
has "badge in window format"        "$(tmux show -gv window-status-format)" "@junban-badge"
# Alt+1 is the first tab: a session whose tabs start at 0 is renumbered from 1.
tmux set -g base-index 0 \; set -g renumber-windows off
tmux new -d -s z0 \; new-window -d -t z0
bash "$ROOT/junban.tmux"
eq  "tabs renumbered from 1"        "$(tmux list-windows -t z0 -F '#I' | tr '\n' ' ')" "1 2 "
tmux new-window -d -t z0 \; kill-window -t z0:1
eq  "closing a tab closes the gap"  "$(tmux list-windows -t z0 -F '#I' | tr '\n' ' ')" "1 2 "
tmux kill-session -t z0

echo "state"
st "$p1" running '{"prompt":"Refactor the billing\n  module please"}'
eq  "running recorded"              "$(get s:1 @junban)" "running"
eq  "prompt recorded, whitespace folded" "$(get s:1 @junban_prompt)" "Refactor the billing module please"
st "$p2" waiting '{}'
eq  "waiting recorded"              "$(get s:2 @junban)" "waiting"
st "$p3" "done" '{}'
eq  "done stays when nobody watches" "$(get s:3 @junban)" "done"
st "$p1" clear
eq  "clear removes state"           "$(get s:1 @junban)" ""
TMUX_PANE="" bash "$S/state.sh" "done" </dev/null; eq "no pane → exit 0" "$?" "0"
TMUX_PANE=$p1 bash "$S/state.sh" bogus </dev/null; eq "unknown state → exit 0" "$?" "0"
eq  "unknown state ignored"         "$(get s:1 @junban)" ""

echo "jump order"
tmux set -w -t s:2 @junban waiting \; set -w -t s:2 @junban_ts 200
tmux set -w -t s:3 @junban waiting \; set -w -t s:3 @junban_ts 100
tmux set -w -t s:1 @junban "done"    \; set -w -t s:1 @junban_ts 50
tmux select-window -t s:1
eq  "longest-waiting first"         "$(JUNBAN_DRY_RUN=1 bash "$S/jump.sh")" "s:3"
tmux set -w -t s:3 @junban idle \; set -w -t s:2 @junban idle
tmux select-window -t s:2
eq  "done when nobody waits"        "$(JUNBAN_DRY_RUN=1 bash "$S/jump.sh")" "s:1"

echo "status"
tmux set -w -t s:2 @junban waiting \; set -w -t s:3 @junban running \; set -w -t s:3 @junban_ts "$(date +%s)"
sum=$(bash "$S/summary.sh")
has "summary counts waiting"        "$sum" "✋1"
has "summary counts done"           "$sum" "✓1"
has "summary counts running"        "$sum" "●1"
has "guide shows waiting banner"    "$(bash "$S/hints.sh")" "1 waiting on you"
has "guide names the jump key"      "$(bash "$S/hints.sh")" "Alt+a to jump"
tmux set -g @junban-lang ja
has "guide in Japanese"             "$(bash "$S/hints.sh")" "返事待ち"
tmux set -g @junban-lang th
has "guide in Thai"                 "$(bash "$S/hints.sh")" "รอคุณตอบ"
tmux set -gu @junban-lang
tmux set -w -t s:2 @junban idle \; set -w -t s:1 @junban idle
has "keys row lists keys when calm" "$(bash "$S/hints.sh" 0 2)" "Alt+f"
has "keys row lists window moves"   "$(plain 0 2)" "Alt+f all agents  Alt+[ ] prev / next  Alt+w close  Alt+n"
tmux set -g @junban-nav-keys off
hasnt "…not when nav keys are off"  "$(plain 0 2)" "Alt+[ ]"
hasnt "…nor Alt+w"                  "$(plain 0 2)" "Alt+w"
tmux set -gu @junban-nav-keys
tmux set -g @junban-lang ja
nav=$(plain 0 2); nav=${nav//[^ -~]/xx}
if [ ${#nav} -le 110 ]; then ok "Japanese keys row fits 110 columns"; else bad "Japanese keys row fits 110 columns" "${#nav} cols"; fi
tmux set -gu @junban-lang
hasnt "single guide row has no keys" "$(bash "$S/hints.sh")" "Alt+n"
tmux set -g @junban-key-jump M-j
has "guide follows remapped keys"   "$(bash "$S/hints.sh" 0 2)" "Alt+j"
tmux set -gu @junban-key-jump

echo "naming"
# windows created with -n start hand-named; make 1 and 3 look like plain new windows
tmux set -w -t s:1 automatic-rename on \; set -w -t s:3 automatic-rename on
nm() { TMUX_PANE=$1 python3 "$S/name.py" <<<"$2"; }
nm "$p1" '{"prompt":"Fix the flaky login test on CI"}'
eq  "renamed from prompt"           "$(get s:1 window_name)" "Fix the flaky login test"
nm "$p1" '{"prompt":"ok"}'
eq  "short reply keeps name"        "$(get s:1 window_name)" "Fix the flaky login test"
nm "$p1" '{"prompt":"進めて"}'
eq  "Japanese filler keeps name"    "$(get s:1 window_name)" "Fix the flaky login test"
nm "$p1" '{"prompt":"/compact please do it now"}'
eq  "slash command ignored"         "$(get s:1 window_name)" "Fix the flaky login test"
tmux rename-window -t s:2 mine \; set -w -t s:2 automatic-rename off
nm "$p2" '{"prompt":"Something completely different"}'
eq  "hand-named window untouched"   "$(get s:2 window_name)" "mine"
tmux set -g @junban-rename off
nm "$p3" '{"prompt":"Should not rename this window"}'
hasnt "rename off respected"       "$(get s:3 window_name)" "Should not"
tmux set -gu @junban-rename

echo "self-heal"
tmux respawn-pane -k -t s:1 'sleep 600'   # stands in for the agent process
wid=$(tmux display -p -t s:1 '#{window_id}'); ppid1=$(tmux display -p -t s:1 '#{pane_pid}')
tmux set -w -t s:1 @junban running \; set -w -t s:1 @junban_ts 1000
printf '{"pid":%d,"tmux":"s:%s.%s","status":"busy","statusUpdatedAt":%d}' "$ppid1" "$wid" "$p1" 2000000 \
  > "$HOME/.claude/sessions/$$.json"
python3 "$S/heal.py"
eq  "busy session left running"     "$(get s:1 @junban)" "running"
printf '{"pid":%d,"tmux":"s:%s.%s","status":"idle","statusUpdatedAt":%d}' "$ppid1" "$wid" "$p1" 2000000 \
  > "$HOME/.claude/sessions/$$.json"
python3 "$S/heal.py"
eq  "Esc-interrupted turn healed"   "$(get s:1 @junban)" "idle"
tmux set -w -t s:1 @junban running \; set -w -t s:1 @junban_ts 3000
python3 "$S/heal.py"
eq  "older idle status ignored"     "$(get s:1 @junban)" "running"
printf '{"pid":%d,"tmux":"s:%s.%s","status":"idle","statusUpdatedAt":%d}' $$ "$wid" "$p1" 9000000 \
  > "$HOME/.claude/sessions/$$.json"
python3 "$S/heal.py"
eq  "same pane id, other process → ignored" "$(get s:1 @junban)" "running"
rm "$HOME/.claude/sessions/$$.json"
tmux set -w -t s:2 @junban running \; set -w -t s:2 @junban_ts 1 \; set -p -t "$p2" @junban_cwd /gone
python3 "$S/heal.py"
eq  "agent exited to shell → cleared" "$(get s:2 @junban)" "idle"
eq  "…and its dir forgotten"        "$(tmux display -p -t "$p2" '#{@junban_cwd}')" ""

fi
if half B; then
echo "Alt+n worktrees and parked agents"
tmux kill-server; sleep 0.2
repo="$WORK/repo"; git init -q "$repo"; mkdir -p "$repo/sub"
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$repo" worktree add -q "$WORK/wt" -b side
tmux -f "$WORK/tmux.conf" new -d -s u -n a -c "$repo" -x 160 -y 40
bash "$ROOT/junban.tmux"
tmux new-window -d -t u:2 -n b -c "$repo/sub"
tmux new-window -d -t u:3 -n c -c "$WORK/wt"
tmux new-window -d -t u:4 -n d -c "$HOME"
tmux new-window -d -t u:5 -n e -c "$repo"     # a plain shell: no agent registered
for w in 1 2 3 4; do tmux set -w -t "u:$w" @junban idle \; set -w -t "u:$w" @junban_ts "$(date +%s)"; done
sleep 0.3   # let pane_current_path settle
scan() { tmux set -g @junban-scan-at 0; python3 "$S/scan.py"; }
tree() { python3 "$S/scan.py" --tree "$1"; }
eq  "agents in a tree counted"      "$(tree "$repo")" "2"
eq  "subdir counts as same tree"    "$(tree "$repo/sub")" "2"
eq  "separate worktree counted apart" "$(tree "$WORK/wt")" "1"
eq  "\$HOME never counted"          "$(tree "$HOME")" "0"
# Sharing a tree is how people work, so it is not flagged (0.3.8).
tmux set -w -t u:1 @junban_shared 2; scan
eq  "old shared flag cleared"       "$(get u:1 @junban_shared)" ""
hasnt "no shared badge"             "$(tmux show -gv @junban-badge)" "@junban_shared"
# ⚠ and ⏱ are one column to tmux but drawn as two-column emoji by xterm.js
# (VS Code), which clips them in half.
hasnt "no ⚠ in the badge"           "$(tmux show -gv @junban-badge)" "⚠"
hasnt "no ⏱ on the guide line"      "$(bash "$S/hints.sh")" "⏱"
# Alt+n's `bash -c "claude --worktree; …"` keeps pane_current_path at the repo
# root while claude works in its worktree; its hooks run there.
git -C "$repo" worktree add -q "$WORK/wt2" -b side2
tmux new-window -d -t u:9 -n f -c "$repo"; p9=$(tmux display -p -t u:9 '#{pane_id}')
(cd "$WORK/wt2" && TMUX_PANE=$p9 bash "$S/state.sh" idle </dev/null)
eq  "hook dir beats pane path"      "$(tree "$repo")" "2"
TMUX_PANE=$p9 bash "$S/state.sh" running <<<"{\"cwd\":\"$repo\"}"
eq  "payload cwd recorded"          "$(tree "$repo")" "3"
TMUX_PANE=$p9 bash "$S/state.sh" running <<<"{\"cwd\":\"$WORK/wt2\"}"
eq  "moving to a worktree counts apart" "$(tree "$repo")" "2"
eq  "agent dir kept per pane"       "$(tmux display -p -t "$p9" '#{@junban_cwd}')" "$WORK/wt2"
TMUX_PANE=$p9 bash "$S/state.sh" clear </dev/null
eq  "closing forgets the agent dir" "$(tmux display -p -t "$p9" '#{@junban_cwd}')" ""
tmux kill-window -t u:9
eq  "new agent here → worktree"     "$(JUNBAN_DRY_RUN=1 bash "$S/new.sh" "$repo")" "claude --worktree"
eq  "new agent in free tree → plain" "$(JUNBAN_DRY_RUN=1 bash "$S/new.sh" "$WORK")" "claude"
tmux set -g @junban-new-worktree off
eq  "worktree switch can be off"    "$(JUNBAN_DRY_RUN=1 bash "$S/new.sh" "$repo")" "claude"
tmux set -gu @junban-new-worktree
tmux set -g @junban-agent-cmd codex
eq  "other agents start plain"      "$(JUNBAN_DRY_RUN=1 bash "$S/new.sh" "$repo")" "codex"
tmux set -gu @junban-agent-cmd
tmux set -w -t u:2 -u @junban
eq  "an agent leaving frees the tree" "$(tree "$repo")" "1"
tmux set -w -t u:3 @junban_ts $(( $(date +%s) - 30 * 3600 ))
tmux set -w -t u:4 @junban running \; set -w -t u:4 @junban_ts 1
scan
eq  "idle for 30h → parked"         "$(get u:3 @junban_stale)" "30"
eq  "running is never parked"       "$(get u:4 @junban_stale)" ""
has "guide counts parked"           "$(bash "$S/hints.sh")" "1 agents untouched"
tmux set -g @junban-scan-at "$(date +%s)"; tmux set -w -t u:3 @junban_ts "$(date +%s)"
python3 "$S/scan.py"
eq  "scan is throttled"             "$(get u:3 @junban_stale)" "30"
scan
eq  "parked clears on activity"     "$(get u:3 @junban_stale)" ""

echo "silent agents"
now=$(date +%s)
eq  "running is never parked, but a day without tools is silent" "$(get u:4 @junban_quiet)" "$(( (now - 1) / 60 ))"
tmux set -w -t u:4 @junban_ts $((now - 20 * 60)) \; set -w -t u:4 @junban_act $((now - 20 * 60)) \; set -w -t u:4 -u @junban_quiet
tmux set -w -t u:2 @junban running \; set -w -t u:2 @junban_ts $((now - 20 * 60)) \; set -w -t u:2 @junban_act $((now - 60))
tmux set -w -t u:1 @junban_ts $((now - 20 * 60))
tmux set -g @junban-notify-cmd "cat >> '$WORK/quiet-note'"; rm -f "$WORK/quiet-note"
scan
eq  "20 min without a tool call → silent" "$(get u:4 @junban_quiet)" "20"
eq  "a recent tool call is not silent"   "$(get u:2 @junban_quiet)" ""
eq  "idle is never silent"               "$(get u:1 @junban_quiet)" ""
has "the badge shows how long"           "$(tmux show -gv @junban-badge)" "#{@junban_quiet}"
has "guide counts silent agents"         "$(bash "$S/hints.sh")" "1 working, no tool activity for 15m+"
has "…and points at the list"            "$(plain 160 1)" "Alt+f to check"
eq  "notify hears about it"              "$(cat "$WORK/quiet-note" 2>/dev/null)" "● d: no tool activity for 20 min"
scan
eq  "…once"                              "$(wc -l < "$WORK/quiet-note" | tr -d ' ')" "1"
tmux set -g @junban-quiet-minutes 30; scan
eq  "the threshold is an option"         "$(get u:4 @junban_quiet)" ""
tmux set -g @junban-quiet-minutes 0; tmux set -w -t u:4 @junban_act 1; scan
eq  "…0 turns it off"                    "$(get u:4 @junban_quiet)" ""
tmux set -gu @junban-quiet-minutes; scan
p4=$(tmux display -p -t u:4 '#{pane_id}')
TMUX_PANE=$p4 bash "$S/state.sh" tool </dev/null
eq  "a tool call clears it at once"      "$(get u:4 @junban_quiet)" ""
near_now() { local v; v=$(get "$1" @junban_act); if [ "${v:-0}" -ge "$now" ]; then ok "$2"; else bad "$2" "$v"; fi; }
near_now u:4 "…and stamps the time"
tmux set -w -t u:4 @junban_act 1 \; set -w -t u:4 @junban_ts 1; scan
TMUX_PANE=$p4 bash "$S/state.sh" "done" </dev/null
eq  "a change of state clears it"        "$(get u:4 @junban_quiet)" ""
TMUX_PANE=$p4 bash "$S/state.sh" clear </dev/null
eq  "closing forgets the stamp"          "$(get u:4 @junban_act)" ""
tmux set -w -t u:4 @junban running \; set -w -t u:4 @junban_ts "$(date +%s)"
tmux set -w -t u:2 @junban idle \; set -w -t u:1 @junban_ts "$(date +%s)"
tmux set -gu @junban-notify-cmd; rm -f "$WORK/quiet-note"

echo "wait meter"
# Timings cross a second boundary now and then, so allow a few seconds.
near() { if [ "$2" -ge "$3" ] && [ "$2" -le $(($3 + 3)) ]; then ok "$1"; else bad "$1" "$2 (want ~$3)"; fi; }
unset XDG_STATE_HOME
log="$HOME/.local/state/junban/waits.tsv"; rm -f "$log"
tmux new-window -d -t u:6 -n m; pm=$(tmux display -p -t u:6 '#{pane_id}')
now=$(date +%s)
st "$pm" waiting '{}'; tmux set -w -t u:6 @junban_ts $((now - 90))
st "$pm" running '{}'
eq  "answering logs the wait"       "$(cut -f3,4 "$log")" "waiting	u:m"
near "wait length recorded"         "$(awk -F'\t' '{print $2 - $1}' "$log")" "90"

st "$pm" "done" '{}'; tmux set -w -t u:6 @junban_ts $((now - 30))
tmux select-window -t u:6; sleep 0.5
eq  "opening a ✓ window clears it"  "$(get u:6 @junban)" "idle"
eq  "…and logs it as a done wait"   "$(tail -n1 "$log" | cut -f3)" "done"
lines=$(wc -l < "$log" | tr -d " ")
st "$pm" running '{}'; st "$pm" "done" '{}'
tmux set -w -t u:6 @junban "done"; st "$pm" clear
eq  "closing an agent logs nothing" "$(wc -l < "$log" | tr -d ' ')" "$lines"
printf '%s\t%s\twaiting\tu:old\n' $((now - 9 * 86400)) $((now - 9 * 86400 + 60)) >> "$log"
printf '%s\t%s\tdone\tu:night\n' $((now - 20000)) "$now" >> "$log"
line=$(bash "$S/stats.sh" --line)
eq  "today: count excludes old days" "$(cut -f3 <<<"$line")" "$((lines + 1))"
near "one long wait capped at 60m"  "$(cut -f1 <<<"$line")" "$((90 + 30 + 3600))"
tmux set -g @junban-meter-cap 10
near "cap is configurable"          "$(bash "$S/stats.sh" --line | cut -f1)" "$((90 + 30 + 600))"
tmux set -gu @junban-meter-cap
for w in 1 2 3 4; do tmux set -w -t "u:$w" -u @junban_stale; done
has "guide shows the meter"         "$(bash "$S/hints.sh")" "kept waiting 1h"
has   "calm row 1 is today's wait"  "$(bash "$S/hints.sh" 110 1)" "kept waiting 1h"
hasnt "…without the keys"           "$(bash "$S/hints.sh" 110 1)" "Alt+f"
has   "calm row 2 is the keys"      "$(bash "$S/hints.sh" 110 2)" "Alt+f"
calm=$(plain 110 1); calm=${calm//[✓·→…]/x}; calm=${calm//[^ -~]/xx}
if [ ${#calm} -le 110 ]; then ok "calm row 1 fits 110 columns"; else bad "calm row 1 fits 110 columns" "${#calm} cols"; fi
hasnt "…without the wait"           "$(bash "$S/hints.sh" 110 2)" "kept waiting"
tmux set -g @junban-lang ja
has "meter in Japanese"             "$(bash "$S/hints.sh")" "今日の待ち時間 1時間"
tmux set -gu @junban-lang
tmux set -g @junban-meter off
hasnt "meter can be turned off"     "$(bash "$S/hints.sh")" "kept waiting 1h"
tmux set -gu @junban-meter
rep=$(bash "$S/stats.sh" 7)
has "report lists today's windows"  "$rep" "u:night"
hasnt "report skips older days"     "$rep" "u:old"

# shellcheck disable=SC2012  # ls -l is the portable way to read modes (stat differs on macOS)
eq  "wait log is private"           "$(ls -ld "$log" | cut -c1-10)" "-rw-------"
# shellcheck disable=SC2012
eq  "…and so is its folder"         "$(ls -ld "${log%/*}" | cut -c1-10)" "drwx------"

echo "change"
ch() { (. "$S/lib.sh"; change "$@"); }
eq  "a halving is -50%"             "$(ch 60 120 15)" "-50%"
eq  "+40% stays a percentage"       "$(ch 140 100 15)" "+40%"
eq  "double or more is a ratio"     "$(ch 330 100 15)" "x3.3"
eq  "…whole above ten"              "$(ch 1500 100 15)" "x15"
eq  "under the floor is noise"      "$(ch 20 10 15)" "="
eq  "under 10% is noise"            "$(ch 1050 1000 15)" "="
eq  "nothing to compare with"       "$(ch 50 0 15)" "="
eq  "garbage in, calm out"          "$(ch abc '' x)" "="
eq  "decimal point in any locale"   "$(LC_ALL=de_DE.UTF-8 ch 230 100 0)" "x2.3"

echo "graphs and mascot"
# Last week: 6 waits of 4 min. This week: 3 min on days 1-3, 2 min five times today.
: > "$log"
for d in 8 9 10 11 12 13; do e=$((now - d * 86400)); printf '%s\t%s\twaiting\tu:a\n' $((e - 240)) "$e" >> "$log"; done
for d in 0 0 0 0 0; do printf '%s\t%s\tdone\tu:b\n' $((now - 125)) $((now - 5)) >> "$log"; done
for d in 1 2 3; do e=$((now - d * 86400)); printf '%s\t%s\tdone\tu:b\n' $((e - 180)) "$e" >> "$log"; done
rep=$(bash "$S/stats.sh" 7)
has "bar for each day"              "$rep" "████████████████"
has "this week against last"        "$rep" "median reply 4m00s → 2m00s "$'\033[32m'"▼50% quicker"
has "personal best"                 "$rep" "Personal best: $(date +%m/%d), median reply 2m00s"
has "streak within the goal"        "$rep" "days in a row with a median reply within 5 min"
has "mascot cheers a quicker week"  "$rep" '[◠ ◠]'
has "…and says why"                 "$rep" "a new personal best today! 50% quicker"
eq  "trend needs 5 waits before"    "$(bash "$S/stats.sh" --line | cut -f4)" "-"
for d in 4 5; do e=$((now - d * 86400)); printf '%s\t%s\tdone\tu:b\n' $((e - 180)) "$e" >> "$log"; done
eq  "trend: today vs last 7 days"   "$(bash "$S/stats.sh" --line | cut -f4)" "-33%"
has "guide says the trend in words"  "$(bash "$S/hints.sh")" "▼33% quicker than the last 7 days"
for d in 0 0 0 0 0 0; do printf '%s\t%s\tdone\tu:b\n' $((now - 605)) $((now - 5)) >> "$log"; done
has "…and when replies got slower"  "$(bash "$S/hints.sh")" "median reply 10m#[fg=#d19a66] ▲3.3× slower than the last 7 days"
hasnt "…with no bare sign"          "$(bash "$S/hints.sh")" "233%"
tmux set -w -t u:6 @junban waiting
has "mascot calls when someone waits" "$(bash "$S/summary.sh")" "[▮ ▮]"
tmux set -w -t u:6 -u @junban
tmux set -g @junban-mascot off
hasnt "mascot can be turned off"     "$(bash "$S/summary.sh")" "▮"
hasnt "…in the report too"           "$(bash "$S/stats.sh" 7)" "[◠ ◠]"
tmux set -gu @junban-mascot

echo "timeline"
slog="$HOME/.local/state/junban/states.tsv"; rm -f "$slog"
tmux new-window -d -t u:7 -n tl; pt=$(tmux display -p -t u:7 '#{pane_id}')
tkey=$(tmux display -p -t u:7 '#{pid}:#{window_id}')
st "$pt" running '{}'; st "$pt" waiting '{}'; st "$pt" waiting '{}'
eq  "each change logged once"       "$(cut -f2 "$slog" | tr '\n' ' ')" "running waiting "
eq  "keyed by server and window"    "$(cut -f3,4 "$slog" | tail -n 1)" "$tkey	u:tl"
eq  "log kept to yourself"          "$(stat -c %a "$slog" 2>/dev/null || stat -f %Lp "$slog")" "600"
st "$pt" clear
eq  "closing the agent ends its row" "$(tail -n 1 "$slog" | cut -f2)" "clear"
st "$pt" clear
eq  "…once"                         "$(grep -c clear "$slog")" "1"
# Yesterday, two windows: A works 10:00-11:00 then waits 5 h (counts 1 h),
# B works 10:30-11:30 under another name it was renamed from.
# Yesterday's midnight from one clock reading (separate date calls can straddle a second).
n2=$(date +%s); mid=$(python3 -c 'import datetime as d; print(int((d.datetime.now().replace(hour=0, minute=0, second=0, microsecond=0) - d.timedelta(days=1)).timestamp()))')
{
  printf '%s\trunning\t9:@1\tu:alpha\n'  $((mid + 36000))
  printf '%s\tdone\t9:@1\tu:alpha\n'     $((mid + 39600))
  printf '%s\tidle\t9:@1\tu:alpha\n'     $((mid + 57600))
  printf '%s\trunning\t9:@2\tu:old-name\n' $((mid + 37800))
  printf '%s\tidle\t9:@2\tu:beta\n'      $((mid + 41400))
} > "$slog"
tl=$(COLUMNS=100 bash "$S/timeline.sh" 1)
has "a row per window"              "$tl" "u:alpha"
has "…named as it was last"         "$tl" "u:beta"
hasnt "…not twice"                  "$tl" "old-name"
has "running time is the union"     "$tl" "agents working 1h30m"
has "waits capped like the meter"   "$tl" "waited on you 1h00m"
has "busiest moment"                "$tl" "up to 2 at once"
has "first to last activity"        "$tl" "Active 10:00–12:00"
has "hour marks"                    "$tl" "10"
has "nothing that day"              "$(COLUMNS=100 bash "$S/timeline.sh" 3)" "Nothing recorded"
# Today: a window still open runs on to now; one that is gone stops at its last change.
if [ $((n2 - mid - 86400)) -gt 700 ]; then
  printf '%s\trunning\t%s\tu:tl\n' $((now - 600)) "$tkey" >> "$slog"
  printf '%s\trunning\t9:@9\tu:gone\n' $((now - 600)) >> "$slog"
  tl=$(COLUMNS=100 bash "$S/timeline.sh")
  has "open window runs to now"     "$tl" "agents working 10m"
  hasnt "closed window drops out"   "$tl" "u:gone"
fi
has "prefix T opens it"             "$(tmux list-keys -T prefix | grep -E ' T +display-popup')" "timeline.sh"
has "doctor counts the log"         "$(bash "$S/doctor.sh")" "states.tsv 7 rows"
tmux kill-window -t u:7

echo "recap"
tmux new-window -d -t u:7 -n r; pr=$(tmux display -p -t u:7 '#{pane_id}')
rc() { TMUX_PANE=$pr python3 "$S/recap.py" "$1" <<<"$2"; }
# shellcheck disable=SC2016  # literal backticks: markdown to strip
rc ask '{"tool_input":{"questions":[{"question":"Merge into **main** or `release`?"}]}}'
eq  "ask: the question, markdown gone" "$(get u:7 @junban_recap)" "Merge into main or release?"
rc notify '{"message":"Claude needs your permission to use Bash"}'
eq  "notify: the permission asked"  "$(get u:7 @junban_recap)" "Claude needs your permission to use Bash"
tr="$WORK/t.jsonl"
{ echo '{"type":"user","message":{"content":"go"}}'
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Earlier reply"}]}}'
  echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}]}}'
  # shellcheck disable=SC2028  # \\n is JSON, not an escape for echo
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"## Result\n\n**All 66 tests pass**; PR #12 opened.\n\nDetails…"}]}}'
} > "$tr"
tmux set -w -t u:7 @junban "done" \; set -w -t u:7 @junban_prompt "fix the flaky test"
done_log="$HOME/.local/state/junban/done.tsv"; rm -f "$done_log"
rc "done" "{\"transcript_path\":\"$tr\"}"
eq  "done: first real line of the last reply" "$(get u:7 @junban_recap)" "All 66 tests pass; PR ＃12 opened."
eq  "done: logged with window and prompt" "$(cut -f2- "$done_log")" "u:r	fix the flaky test	All 66 tests pass; PR ＃12 opened."
rc "done" '{"last_assistant_message":"Blocked: need the API key for staging"}'
eq  "done: payload message preferred" "$(get u:7 @junban_recap)" "Blocked: need the API key for staging"
tmux set -w -t u:7 @junban running
rc "done" '{"last_assistant_message":"Too late, you moved on"}'
eq  "late recap after a new prompt dropped" "$(get u:7 @junban_recap)" "Blocked: need the API key for staging"
st "$pr" running '{"prompt":"now deploy it"}'
eq  "new prompt clears the recap"   "$(get u:7 @junban_recap)" ""
tmux set -g @junban-recap off
rc ask '{"tool_input":{"questions":[{"question":"Should not appear"}]}}'
eq  "recap off respected"           "$(get u:7 @junban_recap)" ""
tmux set -gu @junban-recap
# banner names what the next window wants
tmux set -w -t u:7 @junban "done" \; set -w -t u:7 @junban_ts 5 \; set -w -t u:7 @junban_recap "tests pass"
has "✓ banner carries the recap"    "$(bash "$S/hints.sh")" "r: tests pass"
tmux set -w -t u:6 @junban waiting \; set -w -t u:6 @junban_ts 9 \; set -w -t u:6 @junban_recap "which branch?"
has "✋ beats ✓ in the banner"       "$(bash "$S/hints.sh")" "m: which branch?"
# fitted to the client width: the recap is cut with …
tmux set -w -t u:6 @junban_recap "はい、英語圏の人には英語で表示されます。いま日本語なのは設定のためです"
has   "narrow terminal cuts the recap with …" "$(plain 70)" "…"
has   "banner survives a narrow terminal" "$(plain 50)" "Alt+a to jump"
long=$(plain 70); long=${long//[✓·→…]/x}; long=${long//[^ -~]/xx}
if [ ${#long} -le 70 ]; then ok "cut line fits the width"; else bad "cut line fits the width" "${#long} cols"; fi
has   "C locale still counts characters" "$(LC_ALL=C plain 70)" "…"
# three rows: the banner (or today's wait) on row 1, the keys on row 2
has   "row 1 carries the banner"      "$(plain 120 1)" "Alt+a to jump"
has   "wide row 1: wait right of the banner" "$(plain 200 1)" "kept waiting"
hasnt "narrow row 1: the banner wins" "$(plain 80 1)" "kept waiting"
has   "row 2 keeps the keys under a banner" "$(plain 200 2)" "Alt+f"
hasnt "no tips on any row"            "$(plain 400 1)$(plain 400 2)$(plain 400)" "💡"
has   "banner row takes a wash of its color" "$(bash "$S/hints.sh" 120 1)" "#[fill=#613b42]"
tmux set -g @junban-tint 0
has   "tint 0 leaves the row plain"   "$(bash "$S/hints.sh" 120 1)" "#[fill=#1e2127]"
tmux set -gu @junban-tint
tmux set -gu @junban-guide-lines; bash "$ROOT/junban.tmux"
eq  "unset → three status rows"      "$(tmux show -gv status)" "3"
has "third row runs the guide"      "$(tmux show -gv 'status-format[2]')" "hints.sh #{client_width} 2"
# Prefix down: the keys row lists what can follow it. Evaluate the branch as if pressed.
pressed() { tmux display -p "$(tmux show -gv "status-format[$1]" | sed 's/#{?client_prefix,/#{?#{==:a,a},/')" | sed 's/#\[[^]]*\]//g'; }
has   "prefix shows what follows it" "$(pressed 2)" "1-9 that window  n/p next / previous window  a next  f all agents"
hasnt "…instead of the guide"        "$(pressed 2)" "Alt+f"
tmux set -g @junban-lang ja; bash "$ROOT/junban.tmux"
has   "prefix hint in Japanese"      "$(pressed 2)" "a 次へ  f 一覧"
tmux set -gu @junban-lang
tmux set -g @junban-prefix-keys off; bash "$ROOT/junban.tmux"
hasnt "prefix keys off → only tmux's own" "$(pressed 2)" "a next"
tmux set -gu @junban-prefix-keys
tmux set -g @junban-guide-lines 2; bash "$ROOT/junban.tmux"
eq  "back to two rows"              "$(tmux show -gv status)" "2"
has "one guide row: prefix hint too" "$(pressed 1)" "f all agents"
hasnt "our third row removed"       "$(tmux show -gv 'status-format[2]')" "hints.sh"
tmux set -w -t u:6 @junban idle
# notifications: the ✓ one comes from recap.py, with the line
notes="$WORK/notes"; : > "$notes"
tmux set -g @junban-notify-cmd "cat >> $notes"
tmux set -w -t u:7 @junban running
st "$pr" "done" '{}'; sleep 0.3
eq  "state.sh leaves ✓ to recap"     "$(cat "$notes")" ""
rc "done" '{"last_assistant_message":"Deployed to staging"}'
eq  "recap sends ✓ with the line"   "$(cat "$notes")" "✓ r: Deployed to staging"
tmux set -gu @junban-notify-cmd
# with a namer model set, the line comes from the model
# A one-shot stub model. It says when it is listening (a cold python3 on a CI
# runner can take longer than any fixed sleep) and gives up after 20s, so a
# request that never comes cannot hang the suite.
ready="$WORK/stub-ready"; rm -f "$ready"
python3 - "$ready" <<'PY' &
import http.server, json, socketserver, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        ok = "final message" in body["messages"][0]["content"] and body["options"]["num_predict"] == 48
        out = json.dumps({"message": {"content": "Model: 3 files fixed" if ok else "wrong prompt"}}).encode()
        self.send_response(200); self.end_headers(); self.wfile.write(out)
    def log_message(self, *a): pass
# socketserver, not HTTPServer: HTTPServer looks up its own hostname on bind,
# which takes seconds on macOS runners.
srv = socketserver.TCPServer(("127.0.0.1", 0), H)
srv.timeout = 20
open(sys.argv[1], "w").write(str(srv.server_address[1]))
srv.handle_request()
PY
stub=$!
for _ in $(seq 100); do [ -s "$ready" ] && break; sleep 0.1; done
port=$(cat "$ready" 2>/dev/null)
tmux set -g @junban-namer-url "http://127.0.0.1:$port" \; set -g @junban-namer-model stub \; set -w -t u:7 @junban "done"
# no_proxy: urllib honours system proxy settings (macOS runners), never wanted for a local stub.
no_proxy='*' NO_PROXY='*' rc "done" '{"last_assistant_message":"Long reply about fixing three files"}'
eq  "model writes the recap"        "$(get u:7 @junban_recap)" "Model: 3 files fixed"
tmux set -gu @junban-namer-url \; set -gu @junban-namer-model
kill "$stub" 2>/dev/null; wait "$stub" 2>/dev/null

# The API key only goes where it was meant to: never $OPENAI_API_KEY to another /v1 server.
keyto() {  # keyto URL [KEYVAR] — the Authorization header ask_llm would send
  tmux set -g @junban-namer-url "$1" \; set -g @junban-namer-model m
  if [ -n "${2:-}" ]; then tmux set -g @junban-namer-key "$2"; else tmux set -gu @junban-namer-key; fi
  OPENAI_API_KEY=sk-openai MINE=sk-mine python3 -c '
import importlib.util, json, sys, urllib.request
spec = importlib.util.spec_from_file_location("n", sys.argv[1]); n = importlib.util.module_from_spec(spec)
sys.argv = ["x"]; spec.loader.exec_module(n)
def fake(req, timeout=0):
    print(req.headers.get("Authorization", "none")); raise SystemExit
urllib.request.urlopen = fake
n.ask_llm(["hi"])' "$S/name.py"
}
eq  "no key to another /v1 server"  "$(keyto http://127.0.0.1:9/v1)" "none"
eq  "\$OPENAI_API_KEY to OpenAI"     "$(keyto https://api.openai.com/v1)" "Bearer sk-openai"
eq  "the named key to any /v1"      "$(keyto http://127.0.0.1:9/v1 MINE)" "Bearer sk-mine"
tmux set -gu @junban-namer-url \; set -gu @junban-namer-model \; set -gu @junban-namer-key

echo "other agents"
tmux new-window -d -t u:8 -n x; px=$(tmux display -p -t u:8 '#{pane_id}')
hk() { TMUX_PANE=$px bash "$S/hook.sh" "$1" "$2" <<<"$3"; }
eq  "codex: hooks print nothing"    "$(hk codex SessionStart '{"source":"startup"}')" ""
eq  "codex SessionStart → idle"     "$(get u:8 @junban)" "idle"
hk codex UserPromptSubmit '{"prompt":"migrate the billing tables"}' >/dev/null
eq  "codex prompt → running"        "$(get u:8 @junban)" "running"
eq  "…and the prompt is kept"       "$(get u:8 @junban_prompt)" "migrate the billing tables"
hk codex PermissionRequest '{"tool_name":"Bash","tool_input":{"command":"psql -c \"drop table t\""}}' >/dev/null
eq  "codex approval → waiting"      "$(get u:8 @junban)" "waiting"
eq  "…recap names the command"      "$(soon u:8 @junban_recap 'Bash: psql -c "drop table t"')" 'Bash: psql -c "drop table t"'
hk codex PostToolUse '{"tool_name":"Bash"}' >/dev/null
eq  "approved → running again"      "$(get u:8 @junban)" "running"
hk codex Interrupt '{}' >/dev/null
eq  "Esc (Interrupt) → idle"        "$(get u:8 @junban)" "idle"
hk codex Stop '{"last_assistant_message":"Migration applied, 3 tables"}' >/dev/null
eq  "codex Stop → done"             "$(get u:8 @junban)" "done"
eq  "…with its recap"               "$(soon u:8 @junban_recap "Migration applied, 3 tables")" "Migration applied, 3 tables"
hk codex SessionEnd '{}' >/dev/null
eq  "codex exit clears the badge"   "$(get u:8 @junban)" ""
eq  "gemini: hooks print JSON"      "$(hk gemini SessionStart '{"source":"startup"}')" "{}"
hk gemini BeforeAgent '{"prompt":"fix the flaky test"}' >/dev/null
eq  "gemini prompt → running"       "$(get u:8 @junban)" "running"
hk gemini Notification '{"notification_type":"ToolPermission","message":"Allow shell: rm -rf build?"}' >/dev/null
eq  "gemini permission → waiting"   "$(get u:8 @junban)" "waiting"
eq  "…recap is its message"         "$(soon u:8 @junban_recap "Allow shell: rm -rf build?")" "Allow shell: rm -rf build?"
hk gemini Notification '{"notification_type":"ToolPermission","message":"Tool Confirm Shell Command requires execution","details":{"type":"exec","title":"Confirm Shell Command","command":"mkdir -p build/out","rootCommand":"mkdir"}}' >/dev/null
eq  "…or the command it will run"   "$(soon u:8 @junban_recap "Shell: mkdir -p build/out")" "Shell: mkdir -p build/out"
hk gemini AfterAgent '{"prompt_response":"[no response text]"}' >/dev/null; sleep 0.5
eq  "gemini AfterAgent → done"      "$(get u:8 @junban)" "done"
eq  "no recap from an empty reply"  "$(get u:8 @junban_recap)" "Shell: mkdir -p build/out"
hk gemini SessionEnd '{}' >/dev/null
eq  "gemini exit clears the badge"  "$(get u:8 @junban)" ""

mkdir -p "$HOME/.codex"; printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"notify-me"}]}]}}' > "$HOME/.codex/hooks.json"
bash "$S/setup.sh" codex >/dev/null; bash "$S/setup.sh" codex >/dev/null
cx=$(cat "$HOME/.codex/hooks.json")
has "setup keeps your own hooks"    "$cx" "notify-me"
eq  "…and adds ours exactly once"   "$(grep -c 'hook.sh codex Stop' <<<"$cx")" "1"
has "setup: Codex timeouts in s"    "$cx" '"timeout": 5'
bash "$S/setup.sh" gemini >/dev/null
has "setup: Gemini timeouts in ms"  "$(cat "$HOME/.gemini/settings.json")" '"timeout": 5000'

echo "doctor"
tmux rename-window -t u:8 "acme-secret-client"
doc=$(bash "$S/doctor.sh")
has "doctor: plugin loaded"         "$doc" "ok    junban.tmux loaded"
has "doctor: badges found"          "$doc" "ok    badges in the window list"
has "doctor: a verdict"             "$doc" "result: "
hasnt "doctor: no window names"     "$doc" "acme-secret-client"
tmux set -g @junban-notify-cmd 'curl -d @- ntfy.sh/my-private-topic'
hasnt "doctor: hides secret options" "$(bash "$S/doctor.sh")" "my-private-topic"
tmux set -gu @junban-notify-cmd
tmux set -gu @junban-dir
has "doctor: says when not loaded"  "$(bash "$S/doctor.sh")" "FAIL  junban.tmux is not loaded"
tmux set -g @junban-dir "$ROOT"
has "help points at the doctor"     "$(bash "$S/help.sh" </dev/null | cat)" "doctor.sh"
has "help shows the version"        "$(bash "$S/help.sh" </dev/null | head -n 3)" "$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$ROOT/.claude-plugin/plugin.json")"

echo "quoting"
qd="$WORK/a'; touch $WORK/PWNED; ' b"; mkdir -p "$qd"
tmux new-window -d -t u:9 -c "$qd"; tmux set -g @junban-agent-cmd true
tmux run -t u:9 "$(tmux list-keys -T root M-n | sed 's/.*run-shell -b "//; s/"$//')"; sleep 1
eq  "Alt+n: a quote in a path runs nothing" "$([ -e "$WORK/PWNED" ] && echo yes || echo no)" "no"
nw=$(tmux list-windows -t u -F '#{window_id} #{@junban_starting}' | awk '$2 == 1 { print $1; exit }')
eq  "Alt+n: ◌ while the agent starts" "$(tmux display -p -t "$nw" '#{E:@junban-badge}' | sed 's/#\[[^]]*\]//g')" "◌ "
tmux kill-window -t "$nw"
tmux set -g @junban-agent-cmd "sleep 5"
TMUX_PANE=$(tmux display -p -t u:9 '#{pane_id}') bash "$S/new.sh" "$WORK"
nw=$(tmux list-windows -t u -F '#{window_id} #{@junban_starting}' | awk '$2 == 1 { print $1; exit }')
spun() { for _ in $(seq 40); do tmux show -wv -t "$nw" @junban_starting_msg 2>/dev/null | grep -q "$1" && { echo yes; return; }; sleep 0.05; done; echo no; }
eq  "Alt+n: a spinner runs while it starts" "$(spun 'Starting sleep')" "yes"
eq  "…without writing into the pane" "$(tmux capture-pane -p -t "$nw" | tr -d ' \n')" ""
tmux set -w -t "$nw" @junban_starting_note "2 agents already work here"
eq  "…and carries the worktree notice" "$(spun '2 agents already work here')" "yes"
TMUX_PANE=$(tmux display -p -t "$nw" '#{pane_id}') bash "$S/state.sh" idle </dev/null
eq  "Alt+n: the first hook ends ◌"  "$(tmux show -wv -t "$nw" @junban_starting 2>/dev/null)" ""
sleep 0.3
eq  "…and the spinner"              "$(tmux show -wv -t "$nw" @junban_starting_msg 2>/dev/null)" ""
tmux kill-window -t "$nw"; tmux set -gu @junban-agent-cmd
# An agent that draws before any hook (Claude's trust prompt): the spinner stops
# and the screen is exactly what the agent drew.
tmux set -g @junban-agent-cmd "printf 'Trust this folder?\\n> No, exit\\033[2;1H'; sleep 5"
TMUX_PANE=$(tmux display -p -t u:9 '#{pane_id}') bash "$S/new.sh" "$WORK"
nw=$(tmux list-windows -t u -F '#{window_id} #{@junban_starting}' | awk '$2 == 1 { print $1; exit }')
sleep 1
eq  "Alt+n: the spinner stops when the agent draws first" "$(tmux show -wv -t "$nw" @junban_starting_msg 2>/dev/null)" ""
eq  "…and the agent's screen is untouched" "$(tmux capture-pane -p -t "$nw" | sed '/^ *$/d')" "Trust this folder?
> No, exit"
tmux kill-window -t "$nw"
tmux set -gu @junban-agent-cmd
tmux set -gu @junban-agent-cmd

echo "VS Code windows"
# Real clients under script(1) so /proc/<client>/environ is genuine. Linux only.
if [ -r /proc/self/environ ] && command -v script >/dev/null 2>&1; then
  mkdir -p "$WORK/rc/remote-cli" "$WORK/a" "$WORK/real/proj" "$WORK/links"
  ln -s "$WORK/real/proj" "$WORK/links/proj"
  # shellcheck disable=SC2016  # $VSCODE_IPC_HOOK_CLI expands when the fake code runs
  printf '#!/bin/sh\necho "$VSCODE_IPC_HOOK_CLI $*" > "%s/raised"\n' "$WORK" > "$WORK/rc/remote-cli/code"
  chmod +x "$WORK/rc/remote-cli/code"
  tmux new -d -s proj -n agent -c "$WORK/real/proj"
  tmux new -d -s bare -n other
  tmux new -d -s vsa -n mine -c "$WORK/a"
  # attach_as SESSION PWD [TERM_PROGRAM] [IPC]
  attach_as() {
    (cd "$2" && sleep 60 | env TERM=xterm TERM_PROGRAM="${3:-}" VSCODE_IPC_HOOK_CLI="${4:-}" \
      PATH="$WORK/rc/remote-cli:$PATH" PWD="$2" script -qfec "tmux attach -t =$1" /dev/null) >/dev/null 2>&1 &
  }
  tty_of() { for _ in 1 2 3 4 5 6 7 8 9 10; do t=$(tmux list-clients -t "=$1" -F '#{client_tty}' | head -n1); [ -n "$t" ] && { echo "$t"; return; }; sleep 0.3; done; }
  attach_as vsa "$WORK/a" vscode ipcA;        ta=$(tty_of vsa)
  attach_as proj "$WORK/links/proj" vscode ipcB; tty_of proj >/dev/null
  sess_of() { tmux list-clients -F '#{client_tty} #S' | awk -v t="$1" '$1 == t { print $2 }'; }
  go() { JUNBAN_CLIENT=$1 bash -c ". '$S/lib.sh'; go_to $2"; }
  go "$ta" proj:1
  eq  "other window shows it → raise that window" "$(cat "$WORK/raised" 2>/dev/null)" "ipcA $WORK/links/proj"
  eq  "raising leaves this terminal alone"  "$(sess_of "$ta")" "vsa"
  rm -f "$WORK/raised"; go "$ta" bare:1
  eq  "no window for it → open its folder"  "$(cat "$WORK/raised" 2>/dev/null)" "ipcA $(tmux display -p -t =bare: '#{session_path}')"
  eq  "…and this terminal stays put"        "$(sess_of "$ta")" "vsa"
  # An agent in a git worktree: its folder would open a window with an empty session.
  git init -q "$WORK/repo" && git -C "$WORK/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i &&
    git -C "$WORK/repo" worktree add -q "$WORK/repo/wt" 2>/dev/null
  tmux new -d -s wtagent -c "$WORK/repo/wt"
  rm -f "$WORK/raised"; go "$ta" wtagent:1
  eq  "no window for an agent in a worktree → switch, not a new window" "$(sess_of "$ta")" "wtagent"
  hasnt "…without calling code"             "$(ls "$WORK")" "raised"
  tmux switch-client -c "$ta" -t =vsa; tmux kill-session -t =wtagent
  # A sibling folder is spelled as this window spells its own (symlinked parent).
  mkdir -p "$WORK/real/me" "$WORK/real/sib"; ln -s "$WORK/real" "$WORK/lp"
  tmux new -d -s me -c "$WORK/real/me"; tmux new -d -s sib -c "$WORK/real/sib"
  attach_as me "$WORK/lp/me" vscode ipcC; tm=$(tty_of me)
  rm -f "$WORK/raised"; go "$tm" sib:1
  eq  "…a sibling keeps this window's spelling" "$(cat "$WORK/raised" 2>/dev/null)" "ipcC $WORK/lp/sib"
  tmux kill-session -t =me; tmux kill-session -t =sib
  tmux switch-client -c "$ta" -t =vsa
  tmux set -g @junban-vscode-raise off; go "$ta" proj:1; tmux set -gu @junban-vscode-raise
  eq  "@junban-vscode-raise off → switch"   "$(sess_of "$ta")" "proj"
  attach_as bare "$WORK/a";                    tw=$(tty_of bare)
  tmux switch-client -c "$ta" -t =vsa; tmux switch-client -c "$tw" -t =vsa
  rm -f "$WORK/raised"; go "$tw" proj:1
  eq  "plain terminal → switch as before"   "$(sess_of "$tw")" "proj"
  hasnt "…without calling code"             "$(ls "$WORK")" "raised"
  # ✓ clears only for a terminal that has focus; a background window's client is no reader.
  pv=$(tmux display -p -t vsa:1 '#{pane_id}')
  TMUX_PANE=$pv bash "$S/state.sh" "done" </dev/null
  eq  "done while its terminal has focus → idle" "$(get vsa:1 @junban)" "idle"
  tmux kill-session -t =proj; tmux kill-session -t =bare; tmux kill-session -t =vsa
else
  echo "  (skipped: needs /proc and script(1))"
fi

echo "popups"
# page.sh in a real pane: scroll keys scroll, anything else closes.
pg() {  # pg N KEYS... — open 1..N, send each key literally, print "top-line closed?"
  tmux new -d -s pg -x 80 -y 12 "seq $1 | bash '$S/page.sh'; echo CLOSED; sleep 30"; sleep 0.5; shift
  for k in "$@"; do tmux send-keys -t pg: -l "$k"; done; sleep 0.4
  printf '%s %s' "$(tmux capture-pane -pt pg: | head -n 1)" "$(tmux capture-pane -pt pg: | grep -c CLOSED)"
  tmux kill-session -t pg:
}
E=$'\033'
eq  "long text opens at the top"      "$(pg 100)" "1 0"
eq  "↓ scrolls"                       "$(pg 100 "${E}[B" "${E}[B")" "3 0"
eq  "wheel scrolls three lines"       "$(pg 100 "${E}[<65;5;5M")" "4 0"
eq  "Space pages"                     "$(pg 100 " ")" "11 0"
eq  "q closes"                        "$(pg 100 q)" "CLOSED 1"
eq  "Esc closes"                      "$(pg 100 "${E}")" "CLOSED 1"
eq  "a click closes"                  "$(pg 100 "${E}[<0;5;5M")" "CLOSED 1"
eq  "Alt+/ again closes"              "$(pg 100 "${E}/")" "CLOSED 1"
eq  "Space closes short text"         "$(pg 3 " ")" "CLOSED 1"

echo "finished work in batches"
tmux new-window -d -t u:17 -n held; ph=$(tmux display -p -t u:17 '#{pane_id}')
eq  "batching off by default"       "$(bash -c ". '$S/lib.sh'; slot_start")" "0"
tmux set -g @junban-done-batch 30
slot=$(bash -c ". '$S/lib.sh'; slot_start")
z=$(date +%z); off=$(( (10#${z:1:2} * 3600 + 10#${z:3:2} * 60) * (${z:0:1}1) ))
eq  "slots follow the wall clock"   "$(( (slot + off) % 1800 ))" "0"
for w in $(tmux list-windows -t u -F '#{window_index}'); do tmux set -w -t "u:$w" -u @junban; done
tmux set -w -t u:17 @junban "done" \; set -w -t u:17 @junban_ts "$(date +%s)"
has "a fresh ✓ is held"             "$(bash "$S/hints.sh" 160 1)" "1 finished, shown at"
hasnt "…without the banner"         "$(bash "$S/hints.sh" 160 1)" "finished →"
tmux set -w -t u:17 @junban_ts $((slot - 60))
has "an earlier slot's ✓ shows"     "$(bash "$S/hints.sh" 160 1)" "1 finished → "
eq  "Alt+a still goes to held ✓"    "$(JUNBAN_DRY_RUN=1 bash "$S/jump.sh")" "u:17"
log="$HOME/.local/state/junban/waits.tsv"; : > "$log"
tmux set -w -t u:17 @junban_ts "$(date +%s)"; st "$ph" idle
eq  "opening a held ✓ is no wait"   "$(wc -l < "$log" | tr -d ' ')" "0"
st "$ph" "done" '{}'; tmux set -w -t u:17 @junban "done" \; set -w -t u:17 @junban_ts $((slot - 60)); st "$ph" idle
eq  "the wait starts when it shows" "$(cut -f1 "$log")" "$slot"
# one notification per slot, listing what finished in it
notes="$WORK/notes"; : > "$notes"
tmux set -g @junban-notify-cmd "cat >> $notes"
tmux set -w -t u:17 @junban "done" \; set -w -t u:17 @junban_ts $((slot - 60)) \; set -w -t u:17 @junban_recap "tests pass"
sleep 0.3; rm -rf "$HOME/.local/state/junban"/digest.*; tmux set -g @junban-digest-at $((slot - 1800))
bash "$S/digest.sh"; bash "$S/digest.sh"
eq  "slot end sends one digest"     "$(cat "$notes")" "✓ 1 finished
- held: tests pass"
tmux set -w -t u:17 @junban running; st "$ph" "done" '{}'; sleep 0.3
TMUX_PANE=$ph python3 "$S/recap.py" "done" <<<'{"last_assistant_message":"Deployed"}'
eq  "no ✓ one by one while batching" "$(grep -c . "$notes")" "2"
tmux set -gu @junban-notify-cmd; tmux set -gu @junban-done-batch; tmux set -gu @junban-digest-at
tmux kill-window -t u:17

echo "what a turn changed"
rv="$WORK/rv"; git init -q "$rv"; printf 'a\nb\nc\n' > "$rv/f.txt"
git -C "$rv" add f.txt; git -C "$rv" -c user.name=t -c user.email=t@t commit -q -m init
tmux new-window -d -t u:17 -n rev -c "$rv"; pv=$(tmux display -p -t u:17 '#{pane_id}')
rvw() { TMUX_PANE=$pv python3 "$S/review.py" "$1" <<<"$2"; }
rvw start "{\"cwd\":\"$rv\"}"; tmux set -w -t u:17 @junban "done"
rvw "done" "{\"cwd\":\"$rv\",\"last_assistant_message\":\"Answered.\"}"
eq  "nothing touched"               "$(get u:17 @junban_review)" "no file changes"
printf 'a\nB\nc\nd\n' > "$rv/f.txt"; git -C "$rv" -c user.name=t -c user.email=t@t commit -qam edit
printf 'x\n' > "$rv/new.txt"; printf 'e\n' >> "$rv/f.txt"
rvw "done" "{\"cwd\":\"$rv\",\"last_assistant_message\":\"Done, see https://github.com/o/r/pull/7 for the PR.\"}"
eq  "files, lines, commits, PR"     "$(get u:17 @junban_review)" "2 files +3 −1 · 1 commit · PR ＃7"
eq  "PR link kept"                  "$(get u:17 @junban_pr)" "https://github.com/o/r/pull/7"
has "✓ banner says what changed"    "$(bash "$S/hints.sh" 160 1)" "2 files +3 −1"
has "Alt+f preview shows the diff"  "$(FZF_PREVIEW_LINES=30 python3 "$S/review.py" preview u:17)" "f.txt"
opened="$WORK/opened"
# shellcheck disable=SC2016  # $1 belongs to the stub browser
printf '#!/bin/sh\necho "$1" > %s\n' "$opened" > "$WORK/browser"; chmod +x "$WORK/browser"
BROWSER="$WORK/browser" bash "$S/switch.sh" --open u:17; sleep 0.3
eq  "Ctrl+o opens the PR"           "$(cat "$opened" 2>/dev/null)" "https://github.com/o/r/pull/7"
tmux set -w -t u:17 @junban running; rvw "done" "{\"cwd\":\"$rv\"}"
eq  "late result after a new prompt dropped" "$(get u:17 @junban_review)" "2 files +3 −1 · 1 commit · PR ＃7"
st "$pv" idle; st "$pv" running '{"prompt":"next task"}'
eq  "a new prompt clears it"        "$(get u:17 @junban_review)" ""
tmux kill-window -t u:17

echo "settings menu"
conf="$HOME/.config/junban/settings.conf"
menu=$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh")
has "menu lists what Alt+n starts"  "$menu" "Alt+n starts"
has "…with its current value"       "$menu" "claude"
has "…a way out"                  "$menu" "Close (q / Esc)"
# shellcheck disable=SC2088  # the menu shows ~ on purpose
has "…and where it saves"           "$menu" "~/.config/junban/settings.conf"
sub=$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh" menu @junban-agent-cmd)
has "Remote Control is on offer"    "$sub" "claude --remote-control"
has "bypass is on offer"            "$sub" "claude --dangerously-skip-permissions"
has "…and asks first"               "$(grep -F 'dangerously-skip' <<<"$sub" | grep -c confirm-before)" "2"
has "current choice is ticked"      "$sub" "✓ claude"
sub=$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh" menu @junban-done-batch)
has "a choice with spaces stays whole" "$sub" "  every 30 min"
eq  "…one item per choice"          "$(grep -c "set @junban-done-batch" <<<"$sub")" "3"
has "silent agents are on the menu" "$menu" "Mark silent agents  #[fg=colour244]after 15 min"
for m in "" "menu @junban-agent-cmd" "menu @junban-lang"; do
  # shellcheck disable=SC2086
  JUNBAN_DRY_RUN=1 bash "$S/settings.sh" $m | grep -E '^(run|confirm|display)' > "$WORK/menu.cmds"
  eq "menu commands parse (${m:-top})" "$(tmux source-file -n "$WORK/menu.cmds" 2>&1)" ""
done
bash "$S/settings.sh" set @junban-mascot off
eq  "a choice applies at once"      "$(tmux show -gv @junban-mascot)" "off"
eq  "…and is saved"                 "$(cat "$conf")" "set -g @junban-mascot 'off'"
bash "$S/settings.sh" set @junban-mascot on
eq  "saving again replaces the line" "$(grep -c junban-mascot "$conf")" "1"
bash "$S/settings.sh" set @junban-agent-cmd "claude --model \"x\" 'it'"
tmux set -gu @junban-agent-cmd; bash "$ROOT/junban.tmux"
eq  "saved choices load with junban, quotes and all" "$(tmux show -gv @junban-agent-cmd)" "claude --model \"x\" 'it'"
bash "$S/settings.sh" set @junban-key-jump M-q; eq "only menu options can be set" "$?" "1"
bash "$S/settings.sh" set @junban-position bottom & bash "$S/settings.sh" set @junban-meter off & wait
has "two saves at once keep both (1)" "$(cat "$conf")" "@junban-position 'bottom'"
has "two saves at once keep both (2)" "$(cat "$conf")" "@junban-meter 'off'"
mkdir "${conf%/*}/.settings.lock"
bash "$S/settings.sh" set @junban-meter on
has "a lock left by a killed save is taken over" "$(cat "$conf")" "@junban-meter 'on'"
eq  "and released after" "$([ -e "${conf%/*}/.settings.lock" ] || [ -L "${conf%/*}/.settings.lock" ] && echo held || echo free)" "free"
ln -s 999999999 "${conf%/*}/.settings.lock"
bash "$S/settings.sh" set @junban-meter off
has "a lock whose saver is gone is taken over" "$(cat "$conf")" "@junban-meter 'off'"
# A save still running past 3 s keeps its lock: taking it over let both rewrite the file.
sleep 30 & holder=$!
ln -s "$holder" "${conf%/*}/.settings.lock"
bash "$S/settings.sh" set @junban-meter on & saver=$!
sleep 4
has "a live save is waited for"      "$(cat "$conf")" "@junban-meter 'off'"
kill "$holder"; wait "$holder" 2>/dev/null; rm -f "${conf%/*}/.settings.lock"; wait "$saver"
has "…and the next save goes in after" "$(cat "$conf")" "@junban-meter 'on'"
bash "$S/settings.sh" set @junban-position top
eq  "…and nothing was saved"         "$(grep -c key-jump "$conf")" "0"
has "keys row shows Alt+,"           "$(plain 160 2)" "Alt+, settings"
printf 'set -g @junban-mascot off\nrun-shell %s/junban.tmux\n# set -g @junban-mascot on\nset -g @junban-mascot on\nset -g @junban-meter off\n' "$ROOT" > "$HOME/.tmux.conf"
menu=$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh")
eq  "a later tmux.conf line is flagged" "$(grep -c '⚠ tmux.conf' <<<"$menu")" "2"
sub=$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh" menu @junban-mascot)
# shellcheck disable=SC2088
has "…naming the line"              "$sub" "~/.tmux.conf line 4 overrides"
has "…with a way to turn it off"    "$sub" "Turn that line off"
eq  "…whose command parses"         "$(grep -E '^confirm' <<<"$sub" > "$WORK/c"; tmux source-file -n "$WORK/c" 2>&1)" ""
bash "$S/settings.sh" disable "$HOME/.tmux.conf" 3 @junban-mascot; eq "a stale line number is refused" "$?" "1"
bash "$S/settings.sh" disable "$HOME/.tmux.conf" 4 @junban-meter; eq "…as is the wrong option" "$?" "1"
eq  "…leaving tmux.conf alone"      "$(sed -n 4p "$HOME/.tmux.conf")" "set -g @junban-mascot on"
ln -s "$HOME/.tmux.conf" "$WORK/linked.conf"; mv "$HOME/.tmux.conf" "$WORK/real.conf"; ln -s "$WORK/real.conf" "$HOME/.tmux.conf"
bash "$S/settings.sh" disable "$HOME/.tmux.conf" 4 @junban-mascot
has "the line becomes a comment"    "$(sed -n 4p "$WORK/real.conf")" "# set -g @junban-mascot on  # turned off by junban"
eq  "…every other line kept"        "$(sed -n 5p "$WORK/real.conf")" "set -g @junban-meter off"
eq  "…a symlinked tmux.conf stays a link" "$(test -L "$HOME/.tmux.conf" && echo link)" "link"
eq  "…with a backup"                "$(sed -n 4p "$WORK/real.conf.junban.bak")" "set -g @junban-mascot on"
eq  "…and the menu's choice applies" "$(tmux show -gv @junban-mascot)" "on"
eq  "no longer flagged"             "$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh" | grep -c '⚠ tmux.conf')" "1"
rm -f "$HOME/.tmux.conf" "$WORK/real.conf"* "$WORK/linked.conf"
rm -f "$conf"; tmux set -gu @junban-agent-cmd; tmux set -gu @junban-mascot; tmux set -gu @junban-meter

echo "updates"
up="$WORK/up"; inst="$WORK/inst"
gq() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
gq init --bare "$up.git"; gq clone "$up.git" "$up"; mkdir -p "$up/.claude-plugin"
rel() { printf '{\n  "version": "%s"\n}\n' "$1" > "$up/.claude-plugin/plugin.json"
        gq -C "$up" add -A; gq -C "$up" commit -m "$1"; [ -z "${2:-}" ] || gq -C "$up" tag "v$1"; gq -C "$up" push origin HEAD:main --tags; }
rel 1.0.0 tag; rel 1.1.0 tag; rel 1.2.0-dev
gq clone "$up.git" "$inst"
ver() { sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$inst/.claude-plugin/plugin.json"; }
back() { gq -C "$inst" checkout main; gq -C "$inst" reset --hard v1.0.0; }
upd() { JUNBAN_UPDATE_DIR=$inst bash "$S/update.sh" "$@"; }
back; tmux set -gu @junban-update
upd; eq "updates follow the newest release" "$(ver)" "1.1.0"
eq  "…on the branch, not a pinned commit" "$(git -C "$inst" symbolic-ref -q --short HEAD)" "main"
upd; eq "…and stop there"              "$(ver)" "1.1.0"
back; tmux set -g @junban-update main
upd; eq "main follows every change"    "$(ver)" "1.2.0-dev"
back; tmux set -g @junban-update off
upd; eq "off updates nothing"          "$(ver)" "1.0.0"
upd now; eq "…unless you ask (Update now)" "$(ver)" "1.1.0"
tmux set -gu @junban-update
back; echo x >> "$inst/.claude-plugin/plugin.json"
upd; eq "local changes are left alone" "$(git -C "$inst" rev-parse --short HEAD)" "$(git -C "$inst" rev-parse --short v1.0.0)"
gq -C "$inst" checkout -- .
gq -C "$inst" checkout --detach v1.0.0
upd; eq "a pinned checkout stays pinned" "$(ver)" "1.0.0"
back; gq -C "$inst" reset --hard v1.1.0; gq -C "$inst" commit --allow-empty -m mine
upd; eq "a branch ahead of the release stays" "$(git -C "$inst" log -1 --format=%s)" "mine"
back; mkdir -p "${XDG_STATE_HOME:-$HOME/.local/state}/junban/update.lock"
upd; eq "one update at a time"         "$(ver)" "1.0.0"
rmdir "${XDG_STATE_HOME:-$HOME/.local/state}/junban/update.lock"
JUNBAN_UPDATE_DIR="$WORK/nowhere" bash "$S/update.sh"; eq "no checkout, no error" "$?" "0"
eq  "the suite never updates itself"  "$(JUNBAN_NO_UPDATE=1 bash "$S/update.sh"; echo $?)" "0"
tmux set -gu @junban_update_day; bash "$S/hints.sh" >/dev/null
eq  "the status line checks once a day" "$(tmux show -gv @junban_update_day)" "$(date +%Y%m%d)"
vf="${XDG_STATE_HOME:-$HOME/.local/state}/junban/version"
rm -f "$vf"; tmux set -g @junban_version 1.0.0; tmux set -gu @junban_version_seen; bash "$S/hints.sh" >/dev/null
eq  "a first install records its version" "$(cat "$vf")" "1.0.0"
tmux set -g @junban_version 1.1.0; bash "$S/hints.sh" >/dev/null
eq  "a new version is told once"      "$(cat "$vf") $(tmux show -gv @junban_version_seen)" "1.1.0 1.1.0"
tmux set -g @junban_version "$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$ROOT/.claude-plugin/plugin.json")"
has "Alt+, offers Update now"         "$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh")" "Update now"
has "…next to the version"            "$(JUNBAN_DRY_RUN=1 bash "$S/settings.sh" | grep "Update now")" "$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$ROOT/.claude-plugin/plugin.json")"

echo "stability"
w31=$(tmux new-window -d -P -F '#{window_id}' -t u: -n 'issue a#[fg=red]b' 'sleep 600')
ps31=$(tmux display -p -t "$w31" '#{pane_id}')
st "$ps31" running '{}'
big=$(head -c 3000000 /dev/zero | tr '\0' x)
t0=$(date +%s%N); printf '%s' "$big" | TMUX_PANE=$ps31 bash "$S/state.sh" tool; t1=$(date +%s%N)
eq  "a tool call while running skips its 3 MB payload" "$(( (t1 - t0) / 1000000 < 300 ))" "1"
st "$ps31" waiting '{}'
printf '%s' "$big" | TMUX_PANE=$ps31 bash "$S/state.sh" tool
eq  "…and after a wait marks it running" "$(get "$w31" @junban)" "running"
st "$ps31" waiting '{}'
tmux set -w -t "$w31" automatic-rename off \; rename-window -t "$w31" 'issue a#[fg=red]b'
out=$(bash "$S/hints.sh" 160 1 2>&1)
hasnt "a # in a window name starts no style" "$out" "a#[fg=red]"
has   "…it shows as ＃"            "$out" "＃"
err=""
for v in 08 00 99999 abc -5 ''; do
  tmux set -g @junban-done-batch "$v"; tmux set -g @junban-tint "$v"; tmux set -g @junban-tint-waiting "$v"
  tmux set -g @junban-stale-hours "$v"; tmux set -g @junban-meter-cap "$v"
  err="$err$(bash "$S/hints.sh" 160 1 2>&1 >/dev/null)$(bash "$S/stats.sh" --line 2>&1 >/dev/null)$(bash "$S/summary.sh" 2>&1 >/dev/null)"
done
eq  "odd numbers in options print no errors" "$err" ""
tmux set -g @junban-tint 999
has "a tint over 100 stays a colour" "$(bash "$S/hints.sh" 160 1)" "#[bg=#"
hasnt "…a valid one"                "$(bash "$S/hints.sh" 160 1 | grep -oE 'bg=#[0-9a-f]+' | awk 'length($0) != 10')" "bg"
tmux set -g @junban-meter-cap "a[\$(touch $WORK/pwned)]"
bash "$S/stats.sh" --line >/dev/null 2>&1; bash "$S/stats.sh" 7 >/dev/null 2>&1
eq  "an option is never run as code" "$(test -e "$WORK/pwned" && echo ran)" ""
for o in @junban-done-batch @junban-tint @junban-tint-waiting @junban-stale-hours @junban-meter-cap; do tmux set -gu "$o"; done
printf 'junk\n1\t2\n%s\t%s.5\twaiting\tx\n%s\t1e20\tdone\ty\n\n' "$now" "$now" "$now" >> "$log"
tmux set -g @junban-color-dim "" \; set -g @junban-color-key "a b	c" \; set -gu @junban-color-muted
eq  "options read in one call, empty and spaced ones too" "$(. "$S/lib.sh"; opt_prefetch @junban-color-dim @junban-color-key @junban-color-muted; printf '%s|%s|%s|%s' "$(opt @junban-color-dim d)" "$(opt @junban-color-key k)" "$(opt @junban-color-muted m)" "${JUNBAN_O__junban_color_key-}")" "d|a b	c|m|a b	c"
tmux set -gu @junban-color-dim \; set -gu @junban-color-key
eq  "a damaged wait log prints no errors" "$(bash "$S/stats.sh" --line 2>&1 >/dev/null; bash "$S/stats.sh" 7 2>&1 >/dev/null)" ""
tmux set -g @junban-lang ../../etc/x
eq  "a language is a name, never a path" "$(. "$S/lib.sh"; junban_lang)" "en"
tmux set -gu @junban-lang
for _ in 1 2 3; do bash "$ROOT/junban.tmux"; done
eq  "reloads add terminal features once" "$(tmux show -s terminal-features | grep -c 'focus:extkeys')" "1"
mkdir -p "$HOME/.config/junban"
printf "set -g @junban-mascot 'off'\nset -g @junban-meter 'off\nset -g @junban-position 'bottom'\n" > "$HOME/.config/junban/settings.conf"
bash "$ROOT/junban.tmux"
eq  "one bad line in settings.conf costs only itself" "$(tmux show -gv @junban-mascot) $(tmux show -gv @junban-position)" "off bottom"
rm -f "$HOME/.config/junban/settings.conf"; tmux set -gu @junban-mascot; tmux set -gu @junban-position; bash "$ROOT/junban.tmux"
tlog="$WORK/trim.tsv"
awk -v n="$now" 'BEGIN { for (i = 0; i < 90000; i++) printf "%d\tdone\t%s\n", n - 200 * 86400 + i, "a long window name to make the file big enough" ; printf "%d\tdone\trecent\n", n }' > "$tlog"
(. "$S/lib.sh"; trim_log "$tlog")
eq  "a big log keeps its last 90 days" "$(wc -l < "$tlog" | tr -d ' ') $(cut -f3 "$tlog")" "1 recent"
tmux set -w -t "$w31" @junban running \; set -w -t "$w31" @junban_ts abc
w32=$(tmux new-window -d -P -F '#{window_id}' -t u: -n parked)
tmux set -w -t "$w32" @junban running \; set -w -t "$w32" @junban_ts 1
printf '[1,2]' > "$HOME/.claude/sessions/1.json"; printf 'null' > "$HOME/.claude/sessions/2.json"
python3 "$S/heal.py"
eq  "one odd window or session file does not stop the repair" "$(get "$w32" @junban)" "idle"
rm -f "$HOME/.claude/sessions/1.json" "$HOME/.claude/sessions/2.json"
tmux kill-window -t "$w31"; tmux kill-window -t "$w32"

fi
if half A; then
echo "theme off"
tmux kill-server; sleep 0.2
tmux -f "$WORK/tmux.conf" new -d -s t
tmux set -g @junban-theme off
tmux setw -g window-status-format "MINE #W"
bash "$ROOT/junban.tmux"; bash "$ROOT/junban.tmux"
f=$(tmux show -gv window-status-format)
has "user format kept"              "$f" "MINE #W"
eq  "badge spliced exactly once"    "$(grep -o junban-badge <<<"$f" | wc -l | tr -d ' ')" "1"

fi

if half A; then
echo "restore after a restart"
tmux kill-server 2>/dev/null; sleep 0.2
tmux -f "$WORK/tmux.conf" new -d -s r -n "fix login" -c "$WORK" 'sleep 600'
tmux new-window -d -t r: -n "old idea" -c "$WORK" 'sleep 600'
st="$HOME/.local/state/junban"; rm -f "$st"/windows*.json
rec() {  # rec WINDOW ID — a Claude Code session record for that window's pane
  local w p pid; w=$(tmux display -p -t "$1" '#{window_id}'); p=$(tmux display -p -t "$1" '#{pane_id}')
  pid=$(tmux display -p -t "$1" '#{pane_pid}')
  printf '{"pid":%d,"tmux":"r:%s.%s","sessionId":"%s","cwd":"%s","status":"idle"}' "$pid" "$w" "$p" "$2" "$WORK" \
    > "$HOME/.claude/sessions/$pid.json"
}
rec r:1 aaa; rec r:2 bbb
# A record left by an agent that exited, naming the same pane: ignored.
printf '{"pid":1,"tmux":"r:%s.%s","sessionId":"old","cwd":"%s"}' "$(tmux display -p -t r:1 '#{window_id}')" "$(tmux display -p -t r:1 '#{pane_id}')" "$WORK" > "$HOME/.claude/sessions/zzz.json"
tmux set -w -t r:1 @junban waiting \; set -w -t r:2 @junban idle \; set -w -t r:2 @junban_stale 30
python3 "$S/restore.py" save
for wj in "$st"/windows-*.json; do case "$wj" in *prev*) ;; *) break ;; esac; done
has "save: which window runs which session" "$(cat "$wj")" '"id": "aaa"'
hasnt "…not a record left by an agent that exited" "$(cat "$wj")" '"id": "old"'
eq  "save: written private"        "$(stat -c %a "$wj" 2>/dev/null || stat -f %Lp "$wj")" "600"
python3 "$S/restore.py" rotate
eq  "same server: nothing to restore" "$(find "$st" -name '*prev*' | grep -c .)" "0"
# A restart: the agents are gone and the server has a new pid.
rm -f "$HOME/.claude/sessions/"*.json
python3 - "$wj" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["pid"] = "1"; json.dump(d, open(p, "w"))
PY
python3 "$S/restore.py" save
has "save never overwrites the list from before the restart" "$(cat "$wj")" '"pid": "1"'
eq  "rotate after a restart"        "$(python3 "$S/restore.py" rotate)" "rotated"
eq  "auto picks the waiting one, not the stale one" "$(python3 "$S/restore.py" list auto | cut -f6)" "aaa"
eq  "…the stale one is offered too" "$(python3 "$S/restore.py" list | cut -f6 | tr '\n' ' ')" "aaa bbb "
tmux kill-window -t r:1
eq  "open auto reopens it, and says what is left" "$(python3 "$S/restore.py" open "echo" auto)" "1	1"
hasnt "…which no longer lists it before its record exists" "$(python3 "$S/restore.py" list | cut -f6)" "aaa"
w=$(tmux list-windows -t r -F '#{window_name}|#{automatic-rename}' | grep '^fix login')
eq  "…with its name kept"           "$w" "fix login|0"
has "…resuming that session"        "$(tmux list-panes -t r -a -F '#{pane_start_command}')" "echo --resume aaa"
has "menu lists the rest"           "$(JUNBAN_DRY_RUN=1 bash "$S/restore.sh" menu)" "r: old idea"
rec "r:fix login" aaa
# A list taller than the terminal: "Restore all" first, the rest cut off with a note.
for pj in "$st"/windows-*prev.json; do python3 - "$pj" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["windows"].append(dict(d["windows"][-1], id="ccc", name="third"))
json.dump(d, open(p, "w"))
PY
done
m=$(JUNBAN_DRY_RUN=1 bash -c "tmux() { if [ \"\$1 \$2 \$3\" = 'display -p #{client_height}' ]; then echo 7; else command tmux \"\$@\"; fi; }; export -f tmux; bash '$S/restore.sh' menu")
eq  "a short screen gets Restore all first" "$(printf '%s\n' "$m" | head -n1)" "Restore all"
has "…and a note for what does not fit" "$m" "and 1 more"
hasnt "…not one already open"       "$(python3 "$S/restore.py" list | cut -f6)" "aaa"
tmux -L other -f /dev/null new -d -s o 'sleep 60'
tmux -L other run-shell "python3 '$S/restore.py' save; python3 '$S/restore.py' rotate" 2>/dev/null; tmux -L other kill-server
eq  "another tmux server keeps its own list" "$(python3 "$S/restore.py" list | cut -f6 | tr '\n' ' ')" "bbb ccc "

echo "reopen a window you closed"
tmux kill-server 2>/dev/null; sleep 0.2
tmux -f "$WORK/tmux.conf" new -d -s r -n "keep" -c "$WORK" 'sleep 600'
tmux new-window -d -t r: -n "shut me" -c "$WORK" 'sleep 600'
rm -f "$st"/windows*.json "$st"/closed-*.json "$st"/reopened.json "$HOME/.claude/sessions/"*.json
rec r:1 kkk; rec "r:shut me" sss
python3 "$S/restore.py" save
eq  "nothing closed yet"            "$(python3 "$S/restore.py" closed)" ""
rec r:1 kk2; python3 "$S/restore.py" save
hasnt "a new session in an open window is not a closed one" "$(python3 "$S/restore.py" closed)" "kkk"
rm -f "$HOME/.claude/sessions/"*.json; rec r:1 kkk; rec "r:shut me" sss; python3 "$S/restore.py" save
tmux kill-window -t "r:shut me"; rm -f "$HOME/.claude/sessions/"*.json; rec r:1 kkk
python3 "$S/restore.py" save
eq  "closing a window remembers its session" "$(python3 "$S/restore.py" closed | cut -f6)" "sss"
for cj in "$st"/closed-*.json; do :; done
eq  "…in a private file"            "$(stat -c %a "$cj" 2>/dev/null || stat -f %Lp "$cj")" "600"
cp "$cj" "$cj.keep"; python3 - "$cj" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["windows"][0]["closed"] -= 8 * 86400; json.dump(d, open(p, "w"))
PY
eq  "…for a week"                   "$(python3 "$S/restore.py" closed)" ""
mv "$cj.keep" "$cj"
m=$(JUNBAN_DRY_RUN=1 bash "$S/restore.sh" menu)
has "the menu offers it"            "$m" "r: shut me · closed"
hasnt "…without Restore all, which is for restarts" "$m" "Restore all"
has "…reopening that session"       "$m" "restore.sh back sss"
eq  "a restart does not reopen it"  "$(python3 "$S/restore.py" list auto)" ""
w=$(python3 "$S/restore.py" back "echo" sss)
has "back reopens it"               "$(tmux list-panes -t "$w" -F '#{pane_start_command}')" "echo --resume sss"
eq  "…under its old name"           "$(tmux display -p -t "$w" '#{window_name}')" "shut me"
eq  "…and it leaves the list"       "$(python3 "$S/restore.py" closed)" ""
eq  "a second try opens nothing"    "$(python3 "$S/restore.py" back "echo" sss)" ""
rm -f "$HOME/.claude/sessions/"*.json
fi

if half B; then
echo "hand off long sessions"
H="$S/handoff.py"
tmux new -d -s ho -n long -x 160 -y 40; ph=$(tmux display -p -t ho:long "#{pane_id}")
tr="$WORK/sess1234abcd.jsonl"
mk_tr() {  # mk_tr TOKENS — a transcript whose last main reply carries TOKENS in total
  { printf '{"type":"assistant","message":{"model":"m","usage":{"input_tokens":1,"cache_read_input_tokens":%d,"cache_creation_input_tokens":0,"output_tokens":9}}}\n' "$(( $1 - 10 ))"
    printf '{"type":"assistant","isSidechain":true,"message":{"model":"m","usage":{"input_tokens":999999}}}\n'
    printf '{"type":"assistant","message":{"model":"<synthetic>","usage":{"input_tokens":5}}}\n'; } > "$tr"; }
hs() { printf '{"session_id":"sess1234abcd","cwd":"%s","transcript_path":"%s"%s}' "$WORK" "$tr" "${1:-}" | TMUX_PANE=$ph python3 "$H" stop; }
mk_tr 150000
eq  "off by default: nothing recorded" "$(hs)$(get "$ph" @junban_handoff_session)" ""
tmux set -g @junban-handoff on; bash "$ROOT/junban.tmux" >/dev/null 2>&1
eq  "on becomes a value hooks from before 0.13 read as off" "$(tmux show -gqv @junban-handoff)" "idle"
mk_tr 220000
eq  "a long session is never asked anything" "$(hs)" ""
eq  "…its size is on the window"      "$(get "$ph" @junban_ctx)" "220000"
eq  "…and which session it is"        "$(get "$ph" @junban_handoff_session)" "sess1234abcd $tr"
tmux set -wu -t "$ph" @junban_ctx
CLAUDE_CODE_ENTRYPOINT=sdk-cli hs
eq  "claude -p records nothing"       "$(get "$ph" @junban_ctx)" ""
# A stand-in for claude: keeps its arguments and answers what $WORK/answer holds.
mkdir -p "$WORK/fake"
cat > "$WORK/fake/claude" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$WORK/args"; echo "pane=${TMUX_PANE:-none}" >> "$WORK/args"
echo run >> "$WORK/runs"
[ -f "$WORK/during" ] && bash "$WORK/during"
cat "$WORK/answer"
FAKE
chmod +x "$WORK/fake/claude"; export WORK; : > "$WORK/runs"
runs() { grep -c . "$WORK/runs"; }
good='{"type":"result","is_error":false,"result":"<handoff>\nDoing: ship it\nNext: wait for review\n## Goal\nship it\n</handoff>"}'
printf '%s' "$good" > "$WORK/answer"
box() { tmux send-keys -t "$ph" "clear; printf '%s\n' '$(printf '─%.0s' $(seq 40))' '$1' '$(printf '─%.0s' $(seq 40))'" Enter; sleep 0.3; }
quiet() {  # quiet MINUTES — the agent has sat idle that long
  local o=$(( $(date +%s) - $1 * 60 ))
  tmux set -w -t "$ph" @junban idle \; set -w -t "$ph" @junban_ts "$o" \; set -w -t "$ph" @junban_act "$o"
}
nt() { PATH="$WORK/fake:$PATH" TMUX_PANE='' python3 "$H" note "$ph"; }
pend() { get "$ph" @junban_handoff_pending; }
scan() { tmux set -gu @junban-handoff-scan-at; PATH="$WORK/fake:$PATH" python3 "$H" reset; sleep 1.5; }
hs; box '❯ '
quiet 30; scan
eq  "idle half an hour: not yet"      "$(runs)" "0"
quiet 120; scan
eq  "idle past the prompt cache: too late, it would pay to read it all" "$(runs)" "0"
quiet 52
hs ',"session_crons":[{"id":"c1"}]'; nt
eq  "a /loop due to wake it stops the clear" "$(runs)" "0"
hs ',"background_tasks":[{"id":"b1"}]'; nt
eq  "…so does work running in the background" "$(runs)" "0"
hs; box '❯ half a draft'; nt
eq  "a draft in the box stops the clear" "$(runs)" "0"
box '❯ '; tmux set -w -t "$ph" @junban "done"; nt
eq  "an unread ✓ is never cleared"    "$(runs)" "0"
mk_tr 50000; hs; quiet 52; nt
eq  "a short session is left alone"   "$(runs)" "0"
mk_tr 220000; hs; quiet 52; printf '{"is_error":false,"result":"no note here"}' > "$WORK/answer"; nt
eq  "no note, no clear"               "$(runs) $(pend)" "1 "
nt
eq  "…and no second try for the same stretch" "$(runs)" "1"
printf '%s' "$good" > "$WORK/answer"
echo "tmux set -w -t '$ph' @junban running" > "$WORK/during"; quiet 53; nt; rm -f "$WORK/during"
eq  "you came back while it was written: no clear" "$(runs) $(pend)" "2 "
quiet 54; box '❯ '
tmux send-keys -t "$ph" "clear; printf '%s\\n\\033[39m❯ \\033[2mTry a test\\033[0m\\n%s\\n' '$(printf '─%.0s' $(seq 40))' '$(printf '─%.0s' $(seq 40))'" Enter; sleep 0.3
scan
note=$(pend | cut -f1)
has "an idle one is cleared, with a note" "$note" "/junban/handoff/"
has "…typed into its box"             "$(tmux capture-pane -p -t "$ph")" "/clear"
eq  "…the note without its markers"   "$(cat "$note")" "$(printf 'Doing: ship it\nNext: wait for review\n## Goal\nship it')"
eq  "…readable by you only"           "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode)[-3:])' "$note")" "600"
eq  "the notes dir is yours only"     "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode)[-3:])' "$HOME/.local/state/junban/handoff")" "700"
a=$(cat "$WORK/args")
has "a copy of the session writes it" "$a" "--fork-session"
has "…leaving no session behind"      "$a" "--no-session-persistence"
has "…with every tool denied"         "$a" "PreToolUse"
has "…on the session's own model"     "$(tr '\n' ' ' < "$WORK/args")" "--model m "
has "…apart from its window"          "$a" "pane=none"
has "the clear is logged"             "$(cat "$HOME/.local/state/junban/resets.tsv")" "220000"
eq  "…and the window forgets the size" "$(get "$ph" @junban_ctx)" ""
st_out=$(printf '{"source":"clear","cwd":"%s"}' "$WORK" | TMUX_PANE=$ph python3 "$H" start)
has "the new session gets the note"   "$st_out" "ship it"
has "…and how to go back"             "$st_out" "/resume"
has "you see what it was doing"       "$(printf '%s' "$st_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["systemMessage"])')" "→ ship it"
has "…and what comes next"            "$(printf '%s' "$st_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["systemMessage"])')" "wait for review"
has "the note is asked for the two lines" "$(cat "$WORK/args")" "Next: what happens next"
has "…and which session to reopen"    "$(printf '%s' "$st_out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["systemMessage"])')" "/resume sess1234abcd"
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q customTitle "$tr" && break; sleep 0.5; done
has "the old session gets a name in /resume" "$(tail -1 "$tr")" '"customTitle":"long · '
eq  "…once"                           "$(pend)" ""
tmux set -w -t "$ph" @junban_handoff_pending "$note	old	t	$(( $(date +%s) - 3600 ))"
hasnt "a /clear that never ran does not bring the note back later" "$(printf '{"source":"clear","cwd":"%s"}' "$WORK" | TMUX_PANE=$ph python3 "$H" start)" "ship it"
has "a fresh start only gets a pointer" "$(printf '{"source":"startup","cwd":"%s"}' "$WORK" | TMUX_PANE=$ph python3 "$H" start)" "Read it only if"
hasnt "…not the note itself"          "$(printf '{"source":"startup","cwd":"%s"}' "$WORK" | TMUX_PANE=$ph python3 "$H" start)" "ship it"
eq  "a bad payload exits quietly"     "$(echo 'not json' | TMUX_PANE=$ph python3 "$H" stop; echo $?)" "0"
tmux set -gu @junban-handoff; tmux kill-session -t ho
fi

if half A; then
echo "plan usage"
U="$S/usage.py"
tmux new -d -s us -n u -x 160 -y 40; pu=$(tmux display -p -t us:u "#{pane_id}")
now=$(date +%s); rs=$((now + 3 * 86400))
sl() {  # sl PCT TOKENS [CONFIG_DIR] — one status line refresh
  printf '{"context_window":{"total_input_tokens":%d},"rate_limits":{"seven_day":{"used_percentage":%d,"resets_at":%d}}}' "$2" "$1" "$rs" |
    TMUX_PANE=$pu CLAUDE_CONFIG_DIR=${3:-} python3 "$U" record; }
sl 40 1000
eq  "the window learns its size"      "$(get "$pu" @junban_ctx)" "1000"
eq  "…and its account"                "$(get "$pu" @junban_acct)" "main"
has "the limit is published"          "$(tmux show -gv @junban_limits)" "main|seven_day|40|0|$rs"
has "the guide shows it"              "$(plain 0 1 main 1000)" "limit 40%"
hasnt "…without a name for one account" "$(plain 0 1 main 1000)" "main 40%"
# An hour ago at 30 %, now 40 %: 60 more points at 10 an hour is 6 hours away.
f="$HOME/.local/state/junban/usage/main.json"
python3 - "$f" "$now" "$rs" <<'PY'
import json, sys
f, now, rs = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
d = json.load(open(f)); d["seven_day_hist"] = [[now - 3600, 30, rs]]; json.dump(d, open(f, "w"))
PY
sl 40 1000
e=$(tmux show -gv @junban_limits | cut -d'|' -f4)
eq  "the pace says when it runs out"  "$(( (e - now + 300) / 3600 ))" "6"
has "…and the guide says so"          "$(plain 0 1 main 1000)" "at this pace, full at"
sl 90 1000 "$HOME/.claude-b"
has "a second account is kept apart"  "$(tmux show -gv @junban_limits)" "b|seven_day|90"
out=$(plain 0 1 b 1000)
has "…the window's own account leads" "$out" "limit b 90%"
has "…the other follows"              "$out" "main 40%"
hasnt "no advice unless asked"        "$out" "→"
tmux set -g @junban-usage-suggest "Alt+u: %s"
has "a suggestion names the roomier one" "$(plain 0 1 b 1000)" "→ Alt+u: main"
hasnt "…not when there is room left"  "$(plain 0 1 main 1000)" "Alt+u"
tmux set -gu @junban-usage-suggest
has "a heavy window says so"          "$(plain 0 1 main 250000)" "this window holds 250k"
hasnt "…a light one does not"         "$(plain 0 1 main 1000)" "this window holds"
tmux set -g @junban-lang ja
has "in Japanese, in 万"              "$(plain 0 1 main 250000)" "この窓は 25万"
tmux set -gu @junban-lang
tmux set -g @junban-usage off
hasnt "off hides it"                  "$(plain 0 1 main 250000)" "limit"
tmux set -gu @junban-usage
eq  "a bad payload exits quietly"     "$(echo 'nope' | python3 "$U" record; echo $?)" "0"
# The status line wrapper: records, then runs the user's own command with the same input.
mkdir -p "$HOME/.local/state/junban/usage"; echo 'cat >/dev/null; echo mine' > "$HOME/.local/state/junban/usage/statusline-next"
eq  "the wrapper keeps your status line" "$(printf '{}' | bash "$S/statusline.sh")" "mine"
echo '{"statusLine":{"type":"command","command":"my-line.sh"}}' > "$HOME/.claude/settings.json"
rm -f "$HOME/.local/state/junban/usage/statusline-next"
python3 "$U" install >/dev/null
has "install points at the wrapper"   "$(cat "$HOME/.claude/settings.json")" "statusline.sh"
eq  "…and remembers yours"            "$(cat "$HOME/.local/state/junban/usage/statusline-next")" "my-line.sh"
python3 "$U" uninstall >/dev/null
has "uninstall puts yours back"       "$(cat "$HOME/.claude/settings.json")" "my-line.sh"
rm -f "$HOME/.claude/settings.json"; tmux set -gu @junban_limits; tmux kill-session -t us
fi

if half B; then
echo "move open sessions onto the installed plugin"
tmux kill-server 2>/dev/null; sleep 0.2
tmux -f /dev/null new -d -s rl -n old -x 120 -y 30
tmux new-window -d -t rl: -n fresh; tmux new-window -d -t rl: -n dev
want="$WORK/home/.claude/plugins/cache/junban/junban/9.9.9"; mkdir -p "$want"
printf '{"plugins":{"junban@junban":[{"scope":"user","installPath":"%s","version":"9.9.9"}]}}' "$want" \
  > "$HOME/.claude/plugins/installed_plugins.json"
rm -f "$HOME/.claude/sessions/"*.json
for w in old fresh dev; do
  pp=$(tmux display -p -t "rl:$w" '#{pane_pid}')
  printf '{"pid":%d,"tmux":"rl:%s.%s","sessionId":"%s"}' "$pp" "$(tmux display -p -t "rl:$w" '#{window_id}')" \
    "$(tmux display -p -t "rl:$w" '#{pane_id}')" "$w" > "$HOME/.claude/sessions/$pp.json"
  tmux set -w -t "rl:$w" @junban idle
  tmux send-keys -t "rl:$w" "clear; printf '%s\n%s\n%s\n' '$(printf '─%.0s' $(seq 40))' '❯ ' '$(printf '─%.0s' $(seq 40))'" Enter
done
tmux set -w -t rl:fresh @junban_plugin "$want"; tmux set -w -t rl:dev @junban_plugin "$WORK/junban"
# A named session shows its name on the box's top rule.
tmux send-keys -t rl:old "clear; printf '%s\n%s\n%s\n' '$(printf '─%.0s' $(seq 40)) my-task ─' '❯ ' '$(printf '─%.0s' $(seq 40))'" Enter
sleep 0.4
python3 "$S/reload.py"
eq  "an old session is sent /reload-plugins, its name on the box or not" "$(tmux display -p -t rl:old '#{@junban_reloaded}')" "$want"
sleep 0.3
has "…typed into its box"             "$(tmux capture-pane -p -t rl:old)" "/reload-plugins"
eq  "a session already on it is left alone" "$(tmux display -p -t rl:fresh '#{@junban_reloaded}')" ""
eq  "…and so is one from another copy" "$(tmux display -p -t rl:dev '#{@junban_reloaded}')" ""
tmux set -w -t rl:old @junban_reloaded "" \; set -w -t rl:old @junban running
tmux set -gu @junban-reload-scan-at; python3 "$S/reload.py"
eq  "a working agent is never typed into" "$(tmux display -p -t rl:old '#{@junban_reloaded}')" ""
tmux set -w -t rl:old @junban idle \; set -g @junban-update off
tmux set -gu @junban-reload-scan-at; python3 "$S/reload.py"
eq  "@junban-update off leaves them all" "$(tmux display -p -t rl:old '#{@junban_reloaded}')" ""
tmux set -gu @junban-update
printf '{"cwd":"%s"}' "$WORK" | TMUX_PANE=$(tmux display -p -t rl:fresh '#{pane_id}') CLAUDE_PLUGIN_ROOT=/p/cache/x bash "$S/state.sh" idle
eq  "a hook records the plugin copy it runs from" "$(tmux display -p -t rl:fresh '#{@junban_plugin}')" "/p/cache/x"
rm -f "$HOME/.claude/sessions/"*.json "$HOME/.claude/plugins/installed_plugins.json"
tmux kill-session -t rl
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

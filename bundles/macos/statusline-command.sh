#!/usr/bin/env bash
# Claude Code status line for macOS. Reads the session JSON on stdin and prints
# two lines:
#   1: user@host in <dir> on <branch> <flags, ahead/behind> +added -deleted
#   2: <model> <effort> at <context bar> NN% caching ↓read ↑write (cache expiry)
#      using [<5-hour bar> NN% (reset)] <7-day bar> NN% (reset)
# Colors are ANSI named colors and follow the terminal theme, except the model
# (orange) and usage (pink), which are fixed truecolor. Runs on the macOS
# bash 3.2 and needs git plus jq (built into macOS 15 and later) or node.
#
# Usage windows: the harness passes rate_limits from each session's own last
# API response, so sessions disagree. Every render merges the harness value
# into a shared cache only when it was observed later than the cached one, and
# draws from the cache, so one active session keeps every session's line
# current. GET /api/oauth/usage, the endpoint /usage uses and not a documented
# API, is polled only as a backup: when the cache has stood still for UPOLL
# seconds or a reset time has passed. Its rate limiting is aggressive and a
# lockout lasts minutes, so a failure backs off (Retry-After, then doubling)
# and leaves its reason in $UERR.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# --- usage cache ---
UDIR="${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline"
UFILE="$UDIR/usage-7d.tsv"    # pct \t reset \t observed (epoch seconds)
U5FILE="$UDIR/usage-5h.tsv"   # same fields for the 5-hour window
ULOCK="$UDIR/refresh.lock"    # mkdir is atomic: one poll across concurrent sessions
UERR="$UDIR/last-error"       # why the last poll failed
UMERR="$UDIR/merge-error"     # why the merge could not date a harness value
USTATE="$UDIR/poll.state"     # next allowed attempt (epoch) and last backoff seconds
UPOLL=300                     # poll interval, and the minimum spacing of attempts
UBOFF=600                     # first failure backoff; doubles up to UBMAX
UBMAX=1800

# NOW, AGE and MT are globals. MT is empty when the file does not exist.
# /usr/bin/stat: a GNU stat earlier on PATH reads -f as something else.
set_now() { NOW=$(date +%s); }
set_mtime() { MT=$(/usr/bin/stat -f %m "$1" 2>/dev/null); }
set_age() {
  set_mtime "$1"
  set_now
  if [ -z "$MT" ]; then AGE=999999; else AGE=$((NOW - MT)); fi
}
ufail() { mkdir -p "$UDIR" 2>/dev/null; printf '%s %s\n' "$(date '+%F %T')" "$1" > "$UERR"; }
mfail() { mkdir -p "$UDIR" 2>/dev/null; printf '%s %s\n' "$(date '+%F %T')" "$1" > "$UMERR"; }

# Reads one window's cache file into W_P W_R W_O. A field that is not a number
# is reset alone: a truncated field would make every comparison false and the
# merge could never repair that window.
read_win() {
  W_P=-1; W_R=0; W_O=0
  [ -f "$1" ] || return 0
  IFS=$'\t' read -r W_P W_R W_O < "$1"
  case "$W_P" in ''|*[!0-9]*) W_P=-1 ;; esac
  case "$W_R" in ''|*[!0-9]*) W_R=0 ;; esac
  case "$W_O" in ''|*[!0-9]*) W_O=0 ;; esac
}

write_win() {
  printf '%s\t%s\t%s\n' "$2" "$3" "$4" > "$1.$$" && mv -f "$1.$$" "$1"
}

# When the harness value was observed (epoch) goes to OBS, empty when unknown.
# The harness replaces its limits wholesale on every response, so the time of
# the transcript's last real response is the time of the value. Side calls,
# subagents and the startup prefetch leave nothing in this file, which makes
# a value look older than it is: the safe direction. Error and synthetic
# entries are not responses. Only the last 1 MB is read.
set_obs() {
  local out st
  OBS=""
  if command -v jq >/dev/null 2>&1; then
    out=$(tail -c 1048576 "$1" 2>/dev/null | jq -R -r -n '
      [ inputs | fromjson? | objects
        | select(.type == "assistant" and .isApiErrorMessage != true
                 and .message.model != "<synthetic>") | .timestamp ]
      | if length == 0 then empty
        else (last | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) end' 2>/dev/null)
    st=$?
  else
    out=$(tail -c 1048576 "$1" 2>/dev/null | node -e '
      let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
        let found=false,ts;
        for(const ln of s.split("\n")){let o;try{o=JSON.parse(ln)}catch(e){continue}
          if(o&&o.type==="assistant"&&o.isApiErrorMessage!==true&&
             !(o.message&&o.message.model==="<synthetic>")){found=true;ts=o.timestamp;}}
        if(!found)return;
        const t=Date.parse(ts);if(!Number.isFinite(t))throw Error("bad timestamp");
        process.stdout.write(String(Math.floor(t/1000)));});' 2>/dev/null)
    st=$?
  fi
  if [ "$st" -ne 0 ]; then mfail "transcript timestamp unreadable: $1"; return; fi
  case "$out" in
    '') ;;
    *[!0-9]*) mfail "transcript timestamp not epoch: $1" ;;
    *) OBS=$out ;;
  esac
}

refresh_usage() {
  mkdir -p "$UDIR" || return 1
  if ! mkdir "$ULOCK" 2>/dev/null; then
    set_age "$ULOCK"
    [ "$AGE" -gt 120 ] && rmdir "$ULOCK" 2>/dev/null   # reclaim a dead lock
    return 1
  fi
  trap 'rmdir "$ULOCK" 2>/dev/null; rm -f "$UDIR/.tmp.$$" "$UDIR/.tmp.$$.out" "$UDIR/.hdr.$$"' EXIT

  # A reused PID can leave an old .hdr behind, whose Retry-After this run would
  # then read: remove it first. Also sweep leftovers of runs killed before
  # their trap ran, while holding the lock.
  rm -f "$UDIR/.hdr.$$"
  find "$UDIR" \( -name '.tmp.*' -o -name '.hdr.*' -o -name '.merge.*' -o -name '*.tsv.*' \) -mmin +60 -delete 2>/dev/null

  # A failure pushes the next allowed attempt back; the render gate honors it,
  # so a trigger that stays true cannot flood the endpoint. A longer 429
  # Retry-After wins over the backoff (capped at 86400). This gate repeats here
  # so that a direct call cannot break the spacing either.
  local pnok pbk
  { read -r pnok pbk < "$USTATE"; } 2>/dev/null
  set_now
  if [ "$NOW" -lt "${pnok:-0}" ] 2>/dev/null; then return 1; fi
  fail_state() {
    local nb ra delay
    nb=$UBOFF
    [ "${pbk:-0}" -gt 0 ] 2>/dev/null && { nb=$((pbk * 2)); [ "$nb" -gt "$UBMAX" ] && nb=$UBMAX; }
    ra=$({ tr -d '\r' < "$UDIR/.hdr.$$"; } 2>/dev/null | awk -F': *' 'tolower($1)=="retry-after"{print $2; exit}')
    case "$ra" in ''|*[!0-9]*) ra=0 ;; esac
    [ "$ra" -gt 86400 ] && ra=86400
    delay=$nb
    [ "$ra" -gt "$delay" ] && delay=$ra
    [ "$delay" -lt "$UPOLL" ] && delay=$UPOLL
    set_now
    printf '%s %s\n' "$((NOW + delay))" "$nb" > "$USTATE"
    ufail "$1"
  }

  local cred token code tmp line pt p7 p7r p5 p5r
  cred=$(security find-generic-password -s 'Claude Code-credentials' -w 2>/dev/null)
  if [ -z "$cred" ]; then fail_state "credentials not readable"; return 1; fi

  if command -v jq >/dev/null 2>&1; then
    token=$(printf '%s' "$cred" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
  else
    token=$(printf '%s' "$cred" | node -e '
      let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
        const o=JSON.parse(s).claudeAiOauth||{};
        if(o.accessToken)process.stdout.write(o.accessToken);});' 2>/dev/null)
  fi
  # The empty values above (jq `// empty`, node `||{}`) are not fallbacks: they
  # route a missing token to this check, which records why and gives up.
  if [ -z "$token" ]; then fail_state "no accessToken in credentials"; return 1; fi

  tmp="$UDIR/.tmp.$$"
  set_now; pt=$NOW   # a polled value is observed when the request is sent
  code=$(curl -sS -o "$tmp" -D "$UDIR/.hdr.$$" -w '%{http_code}' --max-time 8 \
    -H "Authorization: Bearer $token" \
    -H 'Content-Type: application/json' \
    -H 'anthropic-beta: oauth-2025-04-20' \
    https://api.anthropic.com/api/oauth/usage 2>/dev/null)
  if [ "$code" != "200" ]; then fail_state "GET /api/oauth/usage -> ${code:-no-response}"; return 1; fi

  # utilization here is already 0-100 (the response headers carry 0-1).
  # resets_at is an ISO string; one not in UTC fails the parse: better to skip
  # this refresh and show an older value than to invent a reset time. A null
  # window becomes -1, which records that the window was not reported.
  if command -v jq >/dev/null 2>&1; then
    line=$(jq -r '
      def ep: if . == null then 0
              else (sub("\\.[0-9]+";"") | sub("\\+00:00$";"Z") | fromdateiso8601) end;
      def pct: if . == null or .utilization == null then -1 else (.utilization|floor) end;
      [ (.seven_day | pct), (.seven_day.resets_at | ep),
        (.five_hour | pct), (.five_hour.resets_at | ep) ] | @tsv' "$tmp" 2>/dev/null)
  else
    line=$(node -e '
      let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
        const j=JSON.parse(s);
        const ep=(v)=>{if(!v)return 0;const t=Date.parse(v);
          if(!Number.isFinite(t))throw Error("bad date");return Math.round(t/1000);};
        const pct=(w)=>(w&&typeof w.utilization==="number")?Math.floor(w.utilization):-1;
        const a=j.seven_day,b=j.five_hour;
        process.stdout.write([pct(a),ep(a&&a.resets_at),pct(b),ep(b&&b.resets_at)].join("\t"));});' < "$tmp" 2>/dev/null)
  fi
  case "$line" in
    *$'\t'*$'\t'*$'\t'*) ;;
    *) fail_state "unexpected usage payload"; return 1 ;;
  esac
  # Same rule as the render merge: the later observation wins. A render may
  # have written a harness value observed after this request was sent.
  IFS=$'\t' read -r p7 p7r p5 p5r <<< "$line"
  read_win "$UFILE"
  [ "$pt" -gt "$W_O" ] && { W_P=$p7; W_R=$p7r; W_O=$pt; }
  write_win "$UFILE" "$W_P" "$W_R" "$W_O" || { fail_state "cache not writable"; return 1; }
  read_win "$U5FILE"
  [ "$pt" -gt "$W_O" ] && { W_P=$p5; W_R=$p5r; W_O=$pt; }
  write_win "$U5FILE" "$W_P" "$W_R" "$W_O" || { fail_state "cache not writable"; return 1; }
  rm -f "$UERR"
  set_now
  printf '%s %s\n' "$((NOW + UPOLL))" 0 > "$USTATE"
}

# Background refresh re-invokes this script; it must branch before stdin is read.
if [ "${1:-}" = "--refresh-usage" ]; then refresh_usage; exit; fi

input=$(cat)   # never $(</dev/stdin): it reads empty under the statusLine spawn

# --- ANSI named colors (follow the terminal palette) ---
# The reset re-applies color 7. A piece left uncolored inherits the dim color
# Claude Code wraps the status line in; under a theme whose inactive color is
# ansi:white (the default dark-ansi) color 7 also gets faint.
R=$'\033[0;37m'
L=$'\033[34m'   # blue: context bar and %
Y=$'\033[33m'   # yellow: user@host
C=$'\033[36m'   # cyan: directory
M=$'\033[35m'   # magenta: git branch and status
G=$'\033[32m'   # green: added lines, cache read
E=$'\033[31m'   # red: deleted lines, cache write
B=$'\033[38;2;247;140;108m'   # orange #F78C6C, fixed: model
P=$'\033[38;2;255;156;172m'   # pink #ff9cac, fixed: usage

# --- fields (jq, else node), one TSV line ---
extract() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$input" | jq -r '
      [ (.workspace.current_dir // .cwd // ""),
        (.model.display_name // "?"),
        ((.context_window.used_percentage // 0) | floor),
        (.context_window.current_usage.cache_read_input_tokens // "-"),
        (.context_window.current_usage.cache_creation_input_tokens // "-"),
        ((.rate_limits.seven_day.used_percentage // -1) | floor),
        (.rate_limits.seven_day.resets_at // 0),
        ((.rate_limits.five_hour.used_percentage // -1) | floor),
        (.rate_limits.five_hour.resets_at // 0),
        (.effort.level // "-"),
        ((.prompt_cache.expires_at // 0) | floor),
        (.transcript_path // "")
      ] | @tsv'
  elif command -v node >/dev/null 2>&1; then
    printf '%s' "$input" | node -e '
      let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
        let j={};try{j=JSON.parse(s)}catch(e){}
        const cw=j.context_window||{}, cu=cw.current_usage||{}, rl=j.rate_limits||{};
        const pct=(w)=>w?Math.floor(w.used_percentage):-1;
        const f=[
          (j.workspace&&j.workspace.current_dir)||j.cwd||"",
          (j.model&&j.model.display_name)||"?",
          Math.floor(cw.used_percentage||0),
          cu.cache_read_input_tokens??"-",
          cu.cache_creation_input_tokens??"-",
          pct(rl.seven_day),
          (rl.seven_day&&rl.seven_day.resets_at)||0,
          pct(rl.five_hour),
          (rl.five_hour&&rl.five_hour.resets_at)||0,
          (j.effort&&j.effort.level)||"-",
          Math.floor((j.prompt_cache&&j.prompt_cache.expires_at)||0),
          j.transcript_path||""
        ];
        process.stdout.write(f.join("\t"));
      });'
  fi
}
IFS=$'\t' read -r cwd model ctxp cread cwrite r7 r7r r5 r5r effort cexp tpath <<EOF
$(extract)
EOF
[ -z "$cwd" ] && cwd="$HOME"
# display_name carries "(1M context)" whenever model.id has the [1m] tag, which
# comes and goes between sessions on the same window size.
model="${model% (1M context)}"
model="${model% (2M context)}"
case "$effort" in ''|-) ;; *) model="$model $effort" ;; esac

# --- git (one porcelain=v2 --branch status) ---
# An idle session does not run git: a per-session cache is redrawn as long as
# it was computed in the same directory, from an unchanged transcript, less
# than GMAX seconds ago. Every open session renders every few seconds, and a
# full status in a large repository is expensive.
GDIR="$UDIR/git"
GMAX=300

# Transcript mtime into TMARK: "none" when the file does not exist yet, empty
# when it exists but cannot be read, and then the cache is not used.
set_tmark() {
  if [ ! -e "$1" ]; then TMARK=none; return; fi
  TMARK=$(/usr/bin/stat -f %Fm "$1" 2>/dev/null)
}

# Runs git and fills the git globals. GOK=0 when status or diff-files failed;
# such a result is not cached.
git_compute() {
  local st nd ln ab a b rest xy x y
  reporoot=""; branch=""; ahead=0; behind=0; staged=0; modified=0; untracked=0; deleted=0; addl=0; dell=0
  GOK=1
  reporoot=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)
  git -C "$cwd" rev-parse --git-dir >/dev/null 2>&1 || return 0
  st=$(git --no-optional-locks -C "$cwd" -c core.fsmonitor=false status --porcelain=v2 --branch 2>/dev/null) || GOK=0
  while IFS= read -r ln; do
    case "$ln" in
      "# branch.head "*) branch="${ln#\# branch.head }" ;;
      "# branch.ab "*)
        ab="${ln#\# branch.ab }"; a="${ab%% *}"; b="${ab#* }"
        ahead="${a#+}"; behind="${b#-}" ;;
      "1 "*|"2 "*)
        rest="${ln#* }"; xy="${rest%% *}"; x="${xy%?}"; y="${xy#?}"
        [ "$x" != "." ] && staged=1
        [ "$y" = "M" ] && modified=1
        { [ "$x" = "D" ] || [ "$y" = "D" ]; } && deleted=1 ;;
      "u "*) modified=1 ;;
      "? "*) untracked=1 ;;
    esac
  done <<< "$st"
  [ -z "$branch" ] && branch=$(git -C "$cwd" symbolic-ref --short HEAD 2>/dev/null)
  # Never git diff here: even with --no-optional-locks it takes index.lock and
  # rewrites the index, colliding with git commands the person runs. The
  # plumbing diff-files does not write the index.
  nd=$(git -C "$cwd" -c core.fsmonitor=false diff-files --numstat 2>/dev/null) || GOK=0
  read -r addl dell < <(printf '%s\n' "$nd" | awk '{a+=$1;d+=$2} END{printf "%d %d", a+0, d+0}')
}

# Loads cache file $1 into the git globals and returns 0 when it was computed
# for this cwd and TMARK less than GMAX seconds ago; otherwise returns 1.
git_load() {
  local c_cwd c_tmark c_at c_root c_branch c_ahead c_behind c_st c_mo c_un c_de c_add c_del v
  [ -f "$1" ] || return 1
  { read -r c_cwd && read -r c_tmark && read -r c_at && read -r c_root && read -r c_branch &&
    read -r c_ahead && read -r c_behind && read -r c_st && read -r c_mo && read -r c_un &&
    read -r c_de && read -r c_add && read -r c_del; } < "$1" || return 1
  [ "$c_cwd" = "$cwd" ] && [ "$c_tmark" = "$TMARK" ] || return 1
  for v in "$c_at" "$c_ahead" "$c_behind" "$c_st" "$c_mo" "$c_un" "$c_de" "$c_add" "$c_del"; do
    case "$v" in ''|*[!0-9]*) return 1 ;; esac
  done
  [ "$c_at" -le "$NOW" ] && [ $((NOW - c_at)) -lt "$GMAX" ] || return 1
  reporoot=$c_root; branch=$c_branch; ahead=$c_ahead; behind=$c_behind; staged=$c_st
  modified=$c_mo; untracked=$c_un; deleted=$c_de; addl=$c_add; dell=$c_del
}

set_now
gfile=""
if [ -n "$tpath" ]; then
  set_tmark "$tpath"
  if [ -n "$TMARK" ]; then gfile="${tpath##*/}"; gfile="$GDIR/${gfile%.jsonl}"; fi
fi
if ! git_load "$gfile"; then
  gat=$NOW
  git_compute
  if [ -n "$gfile" ] && [ "$GOK" = 1 ]; then
    # Only a session's first write sweeps records unused for a day; a live
    # session rewrites its own every GMAX.
    [ -f "$gfile" ] || { mkdir -p "$GDIR"; find "$GDIR" -type f -mmin +1440 -delete 2>/dev/null; }
    printf '%s\n' "$cwd" "$TMARK" "$gat" "$reporoot" "$branch" "$ahead" "$behind" \
      "$staged" "$modified" "$untracked" "$deleted" "$addl" "$dell" > "$GDIR/.tmp.$$" &&
      mv -f "$GDIR/.tmp.$$" "$gfile"
  fi
fi

# --- directory: repo root name + path inside it, last three segments ---
if [ -n "$reporoot" ]; then
  # git prints the physical root; a cwd reached through a symlink (/tmp, /var)
  # only shares a prefix with it once resolved.
  rel=${cwd#"$reporoot"}
  [ "$rel" = "$cwd" ] && { rel=$(cd "$cwd" 2>/dev/null && pwd -P) && rel=${rel#"$reporoot"}; }
  disp="${reporoot##*/}${rel}"
else
  case "$cwd" in
    "$HOME")    disp="~" ;;
    "$HOME"/*)  disp="~${cwd#$HOME}" ;;
    *)          disp="$cwd" ;;
  esac
fi
oldIFS=$IFS; IFS=/; set -- $disp; IFS=$oldIFS
segs=(); for s in "$@"; do [ -n "$s" ] && segs+=("$s"); done
n=${#segs[@]}
if [ "$n" -gt 3 ]; then
  disp="${segs[$((n-3))]}/${segs[$((n-2))]}/${segs[$((n-1))]}"
fi

# --- helpers ---
bar() { awk -v p="${1:-0}" 'BEGIN{e[1]="▏";e[2]="▎";e[3]="▍";e[4]="▌";e[5]="▋";e[6]="▊";e[7]="▉";u=int(p/100*64+0.5);u=(u>64)?64:((u<0)?0:u);f=int(u/8);r=u%8;s="";for(i=0;i<f;i++)s=s"█";if(r>0)s=s e[r];for(i=f+(r>0?1:0);i<8;i++)s=s" ";printf"%s",s}'; }
# current_usage is null before the first API call and right after /compact:
# no value ("-", or empty when extraction failed) is kept apart from a
# measured 0.
hum() {
  case "$1" in
    ''|-) printf '%s' '-' ;;
    0)    printf '%s' '0k' ;;
    *)    awk -v t="$1" 'BEGIN{if(t>=1000000)printf"%.1fM",t/1000000;else if(t>=1000)printf"%.1fk",t/1000;else printf"%d",t}' ;;
  esac
}
remain() { local d dd hh mm o; d=$(( ${1:-0} - NOW )); [ "$d" -lt 0 ] && d=0
  dd=$((d/86400)); hh=$(((d%86400)/3600)); mm=$(((d%3600)/60)); o=""
  [ "$dd" -gt 0 ] && o="${o}${dd}d"; { [ "$dd" -gt 0 ] || [ "$hh" -gt 0 ]; } && o="${o}${hh}h"; o="${o}${mm}m"; printf '%s' "$o"; }

# --- line 1 ---
# A failed hostname leaves the host out rather than inventing a machine name:
# the line is there to say which context this is.
host=$(hostname -s 2>/dev/null || true); user="${USER:-$(whoami)}"
l1="${Y}${user}${host:+@$host}${R} in ${C}${disp}${R}"
if [ -n "$branch" ]; then
  l1="$l1 on ${M} ${branch}${R}"
  grp=""
  [ "$staged" = 1 ]    && grp="${grp}+"
  [ "$modified" = 1 ]  && grp="${grp}!"
  [ "$untracked" = 1 ] && grp="${grp}?"
  [ "$deleted" = 1 ]   && grp="${grp}✘"
  [ "${ahead:-0}" -gt 0 ] 2>/dev/null && grp="${grp}⇡${ahead}"
  [ "${behind:-0}" -gt 0 ] 2>/dev/null && grp="${grp}⇣${behind}"
  [ -n "$grp" ] && l1="$l1 ${M}${grp}${R}"
  [ "${addl:-0}" -gt 0 ] 2>/dev/null && l1="$l1 ${G}+${addl}${R}"
  [ "${dell:-0}" -gt 0 ] 2>/dev/null && l1="$l1 ${E}-${dell}${R}"
fi

# --- line 2: model, context, cache, usage ---
l2="${B}${model}${R} at ${L}$(bar "$ctxp") ${ctxp}%${R}"
set_now
ccd=""
if [ "${cexp:-0}" -gt 0 ] 2>/dev/null; then
  cleft=$((cexp - NOW))
  if [ "$cleft" -le 0 ]; then ccd="expired"
  elif [ "$cleft" -lt 60 ]; then ccd="${cleft}s"
  else ccd="$(remain "$cexp")"; fi
  ccd=$'\033[0m'" ($ccd)${R}"   # uncolored: Claude Code draws it in its dim color
fi
l2="$l2 caching ${G}↓$(hum "$cread")${R} ${E}↑$(hum "$cwrite")${R}${ccd}"

# Merge one window's harness value ($2 pct, $3 reset) into cache file $1; the
# merged value goes to D_P D_R D_O. One rule: the later observation wins.
# Freshness is never inferred from the reset time or the percentage, since a
# reset grant can lower the value while keeping the reset time. A harness
# value whose reset has passed is refused (reset 0 means unknown and passes).
# With no live value in the cache the harness value is taken whatever its
# observation time; an undated one goes in only then, as observed 0, and the
# next dated observation replaces it.
OBS_DONE=0
merge_win() {
  local f=$1 hp=$2 hr=$3 live want floor
  read_win "$f"; D_P=$W_P; D_R=$W_R; D_O=$W_O
  live=0; { [ "$D_P" -ge 0 ] && { [ "$D_R" -eq 0 ] || [ "$D_R" -ge "$NOW" ]; }; } && live=1
  want=0
  { [ "${hp:--1}" -ge 0 ] && { [ "${hr:-0}" -eq 0 ] || [ "${hr:-0}" -ge "$NOW" ]; } && \
    { [ "$hp" -ne "$D_P" ] || [ "${hr:-0}" -ne "$D_R" ]; }; } 2>/dev/null && want=1
  [ "$want" = 1 ] || return 0
  # The transcript mtime is no earlier than any entry in it, so an mtime at or
  # below the cached observation refuses the value without reading the file.
  # With no live value the observation must be recorded: floor -1 always reads.
  floor=-1
  [ "$live" = 1 ] && floor=$D_O
  MT=""
  [ -n "$tpath" ] && set_mtime "$tpath"
  if [ -n "$MT" ]; then
    [ "$MT" -le "$floor" ] && return 0
    [ "$OBS_DONE" = 1 ] || { set_obs "$tpath"; OBS_DONE=1; }
  else
    OBS=""
  fi
  if [ "$live" = 0 ] || { [ -n "$OBS" ] && [ "$OBS" -gt "$D_O" ]; }; then
    D_P=$hp; D_R=${hr:-0}; D_O=${OBS:-0}
    mkdir -p "$UDIR" 2>/dev/null
    write_win "$f" "$D_P" "$D_R" "$D_O"
  fi
}
if { [ "${r7:--1}" -ge 0 ] || [ "${r5:--1}" -ge 0 ]; } 2>/dev/null && [ -z "$tpath" ]; then
  mfail "rate_limits without transcript_path"
fi
merge_win "$U5FILE" "$r5" "$r5r"; d5=$D_P; d5r=$D_R
merge_win "$UFILE" "$r7" "$r7r"; d7=$D_P; d7r=$D_R

# Poll only when the cache has stood still for UPOLL seconds or a reset time
# has passed. The mtime is the last change of the value, an approximation of
# idleness: it also fires during light activity when the value holds for five
# minutes, which costs only the base interval. poll.state, left by the refresh
# whether it succeeded or failed, holds back any attempt before its time, so a
# trigger condition with a hole in it still cannot exceed that rate.
uage=999999; [ -f "$UFILE" ] && { set_age "$UFILE"; uage=$AGE; }
need=0
[ "$uage" -gt "$UPOLL" ] && need=1
{ [ "${d7r:-0}" -gt 0 ] && [ "$NOW" -gt "$d7r" ]; } 2>/dev/null && need=1
{ [ "${d5:--1}" -ge 0 ] && [ "${d5r:-0}" -gt 0 ] && [ "$NOW" -gt "$d5r" ]; } 2>/dev/null && need=1
if [ "$need" = 1 ] && [ -f "$USTATE" ]; then
  { read -r nok _ < "$USTATE"; } 2>/dev/null
  [ "$NOW" -lt "${nok:-0}" ] 2>/dev/null && need=0
fi
[ "$need" = 1 ] && { "${BASH_SOURCE[0]}" --refresh-usage >/dev/null 2>&1 & }

# The 5-hour window shows only until its reset: an account that stops
# reporting it then loses the stale value on its own. The 7-day window keeps
# its last value, with (0m), until the poll that the passed reset triggers.
use=""
if { [ "${d5:--1}" -ge 0 ] && [ "${d5r:-0}" -gt 0 ] && [ "$d5r" -ge "$NOW" ]; } 2>/dev/null; then
  use="$(bar "$d5") ${d5}% ($(remain "$d5r"))"
fi
if [ "${d7:--1}" -ge 0 ] 2>/dev/null; then
  cd7=""; [ "${d7r:-0}" -gt 0 ] 2>/dev/null && cd7=" ($(remain "$d7r"))"
  use="${use:+$use }$(bar "$d7") ${d7}%${cd7}"
fi
[ -n "$use" ] && l2="$l2 using ${P}${use}${R}"

printf '%s\n' "$l1"
printf '%s\n' "$l2"

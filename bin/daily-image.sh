#!/bin/zsh
# Three wallpapers per day inside the working window:
#   morning slot   (from 09:00): try 1 Bing Image of the Day, try 2 Wikimedia Commons
#   afternoon slot (from 13:00): try 1 + 2 Wikimedia Commons (random featured picture)
#   evening slot   (from 19:00): a saved picture from Favorites/ - NO downloading
# History: last 300 images (name + content hash) in history.json. If every try is a repeat, the last one is
# shown anyway. Started by launchd at 09:00, 13:00, 19:00 and at login (missed times run on wake).
# This is the scheduled job, started by launchd. To use it by hand, run the `daily-image` command
# (`daily-image help`). Full docs: `daily-image docs`
set -u
DIR="${DAILY_DIR:-$HOME/Pictures/DailyImages}"
FAV="$DIR/Favorites"       # evening pictures (yours; never downloaded or deleted by the script)
HIST="$DIR/history.json"   # history of shown/skipped images (JSON, see docs)
KEEP=10            # image files kept on disk
HISTORY=300        # images remembered as "already shown"
MORNING=09:00      # morning slot starts (Bing first)
AFTERNOON=13:00    # afternoon slot starts (Wikimedia)
EVENING=19:00      # evening slot starts (favorite, no download)
END=21:00          # no changes at or after this time
UA="DailyImages/1.0 (personal wallpaper script)"
JQ=/usr/bin/jq     # built into macOS 15+
mkdir -p "$DIR"; chmod 700 "$DIR"; DIR=${DIR:A}   # :A = real path (the sandbox needs it; /var -> /private/var)

# ---------- run log ----------
# One line per run: start, end, duration, who started it, slot, result. Keeps the last $LOG_DAYS days.
# Written on every exit by the EXIT trap below, so runs that do nothing are logged too.
zmodload zsh/datetime
LOG="${DAILY_LOG:-}"; [[ -z "$LOG" && -n "${DAILY_DIR:-}" ]] && LOG="$DIR/run.log"   # tests log in their own folder
LOG="${LOG:-$HOME/Library/Logs/daily-image.log}"
LOG_DAYS=10
RUN_START=$EPOCHREALTIME
RESULT=failed DETAIL="stopped unexpectedly"      # every exit point below overwrites these
if [[ "${1:-}" == --timer ]]; then TRIGGER=timer   # launchd passes --timer (09/13/19:00, login, wake)
else TRIGGER=manual; fi

# human_duration SECONDS -> 0.4s, 12s, 2m05s, 1h03m (one word, so the log columns stay aligned)
human_duration() {
  local -i t=$1
  if (( $1 < 10 )); then printf '%.1fs' $1
  elif (( t < 60 )); then printf '%ds' $t
  elif (( t < 3600 )); then printf '%dm%02ds' $(( t / 60 )) $(( t % 60 ))
  else printf '%dh%02dm' $(( t / 3600 )) $(( t % 3600 / 60 )); fi
}

log_run() {
  local end=$EPOCHREALTIME cutoff=$(date -v-${LOG_DAYS}d +%Y-%m-%d) line
  line=$(printf '%s  %s  %-7s  %-6s  %-9s  %-13s  %s' \
    "$(strftime '%Y-%m-%d %H:%M:%S' ${RUN_START%.*})" "$(strftime '%H:%M:%S' ${end%.*})" \
    "$(human_duration $(( end - RUN_START )))" "$TRIGGER" "${SLOT_NOW:--}" "$RESULT" "$DETAIL")
  mkdir -p "${LOG:h}"
  { [[ -f "$LOG" ]] && awk -v c="$cutoff" '$1 >= c' "$LOG"; print -r -- "$line"; } > "$LOG.tmp" \
    && mv "$LOG.tmp" "$LOG" && chmod 600 "$LOG"
}
trap log_run EXIT

CURL=(curl -fsS --proto '=https' --proto-redir '=https' -A "$UA" --retry 2 --retry-delay 5)   # no -L: never follows redirects
# A connection that died while the Mac slept just hangs: give up on it fast (no connect in 15s, or
# under 1 KB/s for 20s) instead of waiting for --max-time, and let --retry start a fresh one.
CURL+=(--connect-timeout 15 --speed-limit 1000 --speed-time 20)
PART="$DIR/.download.part"     # file being downloaded
WORK="$DIR/.work"              # the only folder the sandbox may touch (fresh per image)

# ---------- sandbox: everything that PARSES downloaded data runs in here ----------
# No network, no access to your files, no starting other programs. Reads only system libraries,
# reads/writes only $WORK. Max 60s CPU. If Bing/Wikimedia sent a file built to exploit the
# image decoder or jq, the exploit would be trapped inside this box.
SANDBOX='(version 1)
(deny default)
(allow process-exec (literal (param "EXEC")))
(allow file-read* (literal (param "EXEC")) (subpath "/System") (subpath "/usr/lib") (subpath "/private/var/db/dyld")
                  (subpath "/Library/Apple") (subpath "/usr/share/icu") (literal "/dev/urandom") (literal "/dev/null") (literal "/"))
(allow file-read-metadata)
(allow file-read* file-write* (subpath (param "WORK")))
(allow sysctl-read)'
# boxed PROGRAM ARGS... -> run PROGRAM inside the sandbox
boxed() { mkdir -p "$WORK/tmp"; ( ulimit -t 60; TMPDIR="$WORK/tmp/" exec /usr/bin/sandbox-exec -p "$SANDBOX" -D EXEC="$1" -D WORK="$WORK" "$@" ); }
REPEAT="$DIR/.repeat.part"     # last downloaded image that turned out to be a repeat
MARKETS=(en-US en-GB en-CA en-AU en-IN de-DE fr-FR ja-JP zh-CN es-ES it-IT pt-BR)
typeset -A SEENSET             # every key and hash in history (loaded once per run)
typeset -A TRIED               # keys already tried in this attempt
typeset -A BGOT                # Bing names already in BING
typeset -a BING                # Bing candidates, "KEY URL", newest first (filled lazily)
MI=0                           # how many Bing markets loaded so far
C_KEY= C_URL= C_NAME= C_SRC=   # current candidate
CAP1= CAP2=                    # caption for the current candidate: name / "place · © credit"
typeset -A BINFO               # Bing name -> its "copyright" text (subject, place, country (© credit))
SCREEN=1.6                     # screen width/height, so the caption lands in the part "Fill Screen" shows
SLOT_NOW=

# delete all but the newest $KEEP images. Only files this script names (DIGITS-DIGITS_Name.jpg) are touched;
# <-> = digits, om = newest first, N = ok if none, . = plain files only (never folders or links)
cleanup() { local f=("$DIR"/<->-<->_*.jpg(N.om)); (( ${#f} > KEEP )) && rm -f -- ${f[KEEP+1,-1]}; return 0; }

# ---------- history.json ----------
# Format: {"version":1,"items":[{"key":"SunsetPoint","hash":"md5:…","source":"bing","slot":"morning","by":"timer","status":"shown","time":"…"}]}
EMPTY_HIST='{"version":1,"items":[]}'
VALID='.version == 1 and (.items | type == "array")
       and all(.items[]; type == "object" and (.key|type) == "string" and (.hash|type) == "string")'

# Make sure history.json exists and is valid. Old .seen text file is converted once.
# A damaged file is kept as history.json.broken-DATE and a fresh one is started.
init_history() {
  if [[ ! -f "$HIST" && -f "$DIR/.seen" ]]; then
    $JQ -R -n '{version: 1, items: [inputs | split(" ") | map(select(. != ""))
        | select(length > 0)
        | { key:  (map(select(startswith("md5:") | not))[0] // ""),
            hash: (map(select(startswith("md5:")))[0] // ""),
            source: "", status: "shown", time: "" }
        | .source = (if .key == "" then "" elif (.key | startswith("wm:")) then "wiki" else "bing" end)]}' \
      "$DIR/.seen" > "$HIST.tmp" && $JQ -e "$VALID" "$HIST.tmp" >/dev/null \
      && mv "$HIST.tmp" "$HIST" && mv "$DIR/.seen" "$DIR/.seen.old"
    rm -f "$HIST.tmp"
  fi
  if [[ -f "$HIST" ]] && ! $JQ -e "$VALID" "$HIST" >/dev/null 2>&1; then
    mv "$HIST" "$HIST.broken-$(date +%Y%m%d-%H%M%S)"
  fi
  [[ -f "$HIST" ]] || print -r -- "$EMPTY_HIST" > "$HIST"
}

# state [all] -> "MORNING_DONE AFTERNOON_DONE EVENING_DONE" (1/0) for today, in one read of history.json.
# Only pictures set by the timer count, so `daily-image show …` never makes the 09:00/13:00/19:00 run skip.
# `state all` counts manual ones too (for `daily-image next`). Entries from before "by" existed count as timer.
state() {
  $JQ -er --arg d "$(date +%Y-%m-%d)" --arg all "${1:-}" '
    def shown_today(s): any(.items[]; .slot == s and (.time | startswith($d)) and (.status | startswith("shown"))
                                      and ($all == "all" or (.by // "timer") == "timer"));
    "\(if shown_today("morning") then 1 else 0 end) \(if shown_today("afternoon") then 1 else 0 end) \(if shown_today("evening") then 1 else 0 end)"' "$HIST" 2>/dev/null
}

load_history() {
  local v
  for v in ${(f)"$($JQ -r '.items[] | .key, .hash | select(. != "")' "$HIST")"}; do [[ -n "$v" ]] && SEENSET[$v]=1; done
}

# seen VALUE -> true if VALUE (a name key or md5:hash) is in history
seen() { [[ -n "${SEENSET[$1]:-}" ]]; }

# mark KEY HASH SOURCE STATUS -> add/replace entry (same key moves to newest), keep last $HISTORY, atomic write
mark() {
  $JQ --arg k "$1" --arg h "$2" --arg s "$3" --arg st "$4" --arg sl "$SLOT_NOW" --arg by "$TRIGGER" \
      --arg t "$(date +%Y-%m-%dT%H:%M:%S%z)" --argjson max $HISTORY \
     '.items |= (map(select($k == "" or .key != $k))
                 + [{key: $k, hash: $h, source: $s, slot: $sl, by: $by, status: $st, time: $t}] | .[-$max:])' \
     "$HIST" > "$HIST.tmp" && $JQ -e "$VALID" "$HIST.tmp" >/dev/null && mv "$HIST.tmp" "$HIST"
  rm -f "$HIST.tmp"
  SEENSET[$1]=1; SEENSET[$2]=1
}

# ---------- wallpaper / download ----------
# Set wallpaper on every screen (built-in macOS API, no extra permissions). NOWALL=1 skips it (testing).
setwall() {
  [[ -n "${NOWALL:-}" ]] && return 0
  /usr/bin/osascript -l JavaScript -e 'function run(a){ObjC.import("AppKit");var u=$.NSURL.fileURLWithPath(a[0]);
    var ws=$.NSWorkspace.sharedWorkspace,s=$.NSScreen.screens;for(var i=0;i<s.count;i++)ws.setDesktopImageURLForScreenOptionsError(u,s.objectAtIndex(i),$({}),null)}' -- "$1" >/dev/null 2>&1
}

# download URL -> $PART is a CLEAN JPEG rebuilt from checked pixels; DL_HASH = md5 of the original download
download() {
  rm -f "$PART"; DL_HASH=
  "${CURL[@]}" --max-time 180 --max-filesize 40000000 -o "$PART" "$1" || { rm -f "$PART"; return 1; }
  DL_HASH="md5:$(/sbin/md5 -q "$PART")"   # hashing only reads bytes, no parsing (used to spot repeats)
  sanitize && return 0
  rm -f "$PART"; rm -rf "$WORK"; return 1
}

# sanitize -> turn the untrusted $PART into a fresh JPEG. The downloaded bytes are only ever parsed
# inside the sandbox, and nothing from them reaches the wallpaper except validated raw pixels.
sanitize() {
  local in="$WORK/in.jpg" bmp="$WORK/img.bmp" out="$WORK/clean.jpg" w h
  rm -rf "$WORK"; mkdir -p "$WORK/tmp"; mv "$PART" "$in"
  [[ "$(head -c 3 "$in" | xxd -p)" == ffd8ff ]] || return 1                       # 1. JPEG signature
  read -r w h <<< "$(boxed /usr/bin/sips -g pixelWidth -g pixelHeight "$in" 2>/dev/null \
                     | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w+0, h+0}')"
  (( w >= 800 && h >= 600 && w <= 12000 && h <= 12000 && w * h <= 50000000 )) || return 1   # 2. sane size (no "bombs")
  boxed /usr/bin/sips -s format bmp "$in" --out "$bmp" >/dev/null 2>&1 || return 1          # 3. decode to raw pixels (boxed)
  check_bmp "$bmp" $w $h || return 1                                                        # 4. strict check of raw pixels
  boxed /usr/bin/sips -s format jpeg -s formatOptions 90 "$bmp" --out "$out" >/dev/null 2>&1 || return 1   # 5. fresh JPEG
  [[ "$(head -c 3 "$out" | xxd -p)" == ffd8ff ]] || return 1
  if [[ -n "$CAP1" ]]; then                                                                 # 6. caption (boxed), on our own JPEG
    boxed /usr/bin/osascript -l JavaScript -e "$CAPTION_JS" "$out" "$WORK/cap.jpg" "$SCREEN" "$CAP1" "$CAP2" >/dev/null 2>&1 \
      && [[ "$(head -c 3 "$WORK/cap.jpg" 2>/dev/null | xxd -p)" == ffd8ff ]] && mv "$WORK/cap.jpg" "$out"   # failed: keep it without text
  fi
  mv "$out" "$PART"; rm -rf "$WORK"
}

# check_bmp FILE W H -> true only for the plain layout sips writes: 54-byte header, 24-bit,
# uncompressed, exactly W x H, file size exactly header + pixels. Anything else is rejected.
u32() { od -An -t u4 -j $2 -N 4 "$1" | tr -d ' '; }
s32() { od -An -t d4 -j $2 -N 4 "$1" | tr -d ' '; }
u16() { od -An -t u2 -j $2 -N 2 "$1" | tr -d ' '; }
check_bmp() {
  local f=$1 w=$2 h=$3 row=$(( ($2 * 3 + 3) / 4 * 4 ))
  [[ "$(head -c 2 "$f")" == BM ]] || return 1
  (( $(u32 $f 10) == 54 && $(u32 $f 14) == 40 && $(s32 $f 18) == w ))  || return 1
  (( $(s32 $f 22) == h || $(s32 $f 22) == -h ))                        || return 1
  (( $(u16 $f 26) == 1 && $(u16 $f 28) == 24 && $(u32 $f 30) == 0 ))   || return 1
  (( $(stat -f %z "$f") == 54 + row * h && $(u32 $f 2) == 54 + row * h ))
}

# install FILE KEY NAME HASH SOURCE STATUS -> move into place, record in history, set wallpaper, exit
install() {
  local name=${3//[^A-Za-z0-9]/}; name=${name[1,60]}; [[ -z "$name" ]] && name=image
  local file="$DIR/$(date +%Y%m%d-%H%M)_${name}.jpg"
  rm -f -- "$DIR"/<->-<->_"$name".jpg(N.)   # older copy of the same image (when showing a repeat)
  mv "$1" "$file"; mark "$2" "$4" "$5" "$6"; setwall "$file"
  RESULT=$([[ "$6" == shown ]] && print downloaded || print repeat)
  DETAIL="$([[ "$5" == bing ]] && print Bing || print Wikimedia): $3"
  rm -f "$PART" "$REPEAT"; cleanup; exit 0
}

# ---------- caption ----------
# Text from Bing/Wikimedia is untrusted: control characters removed, spaces collapsed, cut to MAX characters.
# Every caption part is optional: a missing or empty part is just left out, and no caption at all is fine too.
clean_text() {   # clean_text TEXT [MAX=80]
  local t=${1//[[:cntrl:]]/ } max=${2:-80}; t=${(j: :)${=t}}
  (( ${#t} > max )) && t="${t[1,max-1]}…"
  print -r -- "$t"
}
# join_dot A B -> "A  ·  B" (skips empty parts)
join_dot() { local a=("${(@)argv:#}"); print -r -- "${(pj:  ·  :)a}"; }

# bing_caption KEY -> CAP1/CAP2 from "Subject, Place, Country (© Credit)"
bing_caption() {
  local c=$(clean_text "${BINFO[$1]:-}" 400) main credit= place=
  main=${c%% \(©*}
  [[ "$c" == *"(©"* ]] && { credit=${c#*\(©}; credit=${${credit%\)*}## }; credit=${credit%%/*}; }   # photographer, no agency
  CAP1=$(clean_text "${main%%, *}"); [[ "$main" == *", "* ]] && place=$(clean_text "${main#*, }")
  credit=$(clean_text "${credit:+© $credit}" 60)
  [[ -z "$CAP1" ]] && CAP1=$(print -r -- "$1" | sed 's/\([a-z]\)\([A-Z0-9]\)/\1 \2/g')   # EmperorAntarctica -> Emperor Antarctica
  CAP2=$(join_dot "$place" "$credit")
  return 0
}

# wiki_title NAME -> readable name: "Norderney, Nordsee am Oststrand -- 2016 -- 5167 (bw)" -> "Norderney, Nordsee am Oststrand"
wiki_title() {
  local t=$(clean_text "$1" 200)
  t=${t%% -- *}                                    # photographers' "-- YEAR -- NUMBER" suffixes
  t=$(print -r -- "$t" | sed -E 's/ \((bw|edit|crop(ped)?|HDR)\)$//; s/ (edit|HDR|panorama)$//; s/[ _-]+[0-9]{1,2}$//')
  clean_text "${t:-$1}"
}

# geocode LAT LON -> "City, Region, Country" from OpenStreetMap (only the photo's coordinates are sent)
geocode() {
  [[ "$1" =~ '^-?[0-9]{1,3}(\.[0-9]+)?$' && "$2" =~ '^-?[0-9]{1,3}(\.[0-9]+)?$' ]] || return 0
  "${CURL[@]}" --retry 0 --max-time 10 "https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$1&lon=$2&zoom=10&accept-language=en" \
    | jget '.address // empty | [(.city // .town // .village // .municipality // .county), .state, .country]
            | map(select(type == "string" and . != ""))
            | reduce .[] as $x ([]; if index([$x]) then . else . + [$x] end) | join(", ")'
}

# Draws the caption macOS lock-screen style: always white text on a soft frosted patch (the picture blurred and
# darkened just behind the text, edges faded), bottom-left of the visible part, wrapped to 36% of its width.
# The patch darkens only as much as the brightness under it needs; the rest of the picture is untouched.
# Runs inside the sandbox: osascript CAPTION_JS IN OUT SCREEN_ASPECT LINE1 LINE2
read -r -d '' CAPTION_JS <<'JSEOF'
function run(a) {
  ObjC.import("AppKit");
  var rep = $.NSBitmapImageRep.imageRepWithData($.NSData.dataWithContentsOfFile(a[0]));
  var W = rep.pixelsWide, H = rep.pixelsHigh, screen = parseFloat(a[2]) || 1.6;
  var vx = 0, vy = 0, vw = W, vh = H;                       // part of the picture "Fill Screen" shows
  if (W / H > screen) { vw = Math.round(H * screen); vx = Math.round((W - vw) / 2); }
  else { vh = Math.round(W / screen); vy = Math.round((H - vh) / 2); }
  var size1 = Math.round(vh * 0.024), size2 = Math.round(size1 * 0.72);
  var left = vx + Math.round(vw * 0.025), bottom = vy + Math.round(vh * 0.045);
  var f1 = $.NSFont.boldSystemFontOfSize(size1), f2 = $.NSFont.systemFontOfSize(size2);
  var para = $.NSMutableParagraphStyle.alloc.init; para.lineBreakMode = $.NSLineBreakByWordWrapping;   // never split a word
  function attrs(font, color, shadow) {
    var k = [$.NSFontAttributeName, $.NSForegroundColorAttributeName, $.NSParagraphStyleAttributeName], v = [font, color, para];
    if (shadow) { k.push($.NSShadowAttributeName); v.push(shadow); }
    return $.NSDictionary.dictionaryWithObjectsForKeys($(v), $(k));
  }
  var s1 = $(a[3] || ""), s2 = $(a[4] || "");
  // Wrap within 36% of the width, so long names never reach the lock screen's centered user name and password box.
  var maxW = Math.round(vw * 0.36), wrap = $.NSStringDrawingUsesLineFragmentOrigin, gap = size2 * 0.4;
  function measure(s, font) {
    if (!s.length) return { width: 0, height: 0 };
    var r = s.boundingRectWithSizeOptionsAttributes({ width: maxW, height: 100000 }, wrap, attrs(font, $.NSColor.whiteColor));
    return { width: Math.ceil(r.size.width), height: Math.ceil(r.size.height) };
  }
  var m1 = measure(s1, f1), m2 = measure(s2, f2);
  var textW = Math.max(m1.width, m2.width), textH = m1.height + (m2.height ? m2.height + gap : 0);

  // The patch behind the text (AppKit/Core Image coordinates: y=0 is the bottom row).
  var pad = Math.round(size1 * 1.3), feather = Math.round(size1 * 0.6);
  var px = Math.max(0, left - pad), py = Math.max(0, bottom - pad), pw = textW + 2 * pad, ph = textH + 2 * pad;

  // Brightness under the patch (colorAtXY: y=0 is the top row). The brightest quarter counts, so one
  // bright cloud behind a word is not averaged away by darker parts around it.
  function lin(v) { return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }
  var lum = [];
  for (var i = 0; i < 32; i++) for (var j = 0; j < 10; j++) {
    var x = Math.round(px + pw * i / 31), y = Math.round(H - py - ph * j / 9);
    var c = rep.colorAtXY(Math.max(0, Math.min(x, W - 1)), Math.max(0, Math.min(y, H - 1)));
    if (c.isNil()) continue;
    c = c.colorUsingColorSpace($.NSColorSpace.sRGBColorSpace);
    lum.push(0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent));
  }
  lum.sort(function (p, q) { return q - p; });
  var top = lum.slice(0, Math.max(1, Math.ceil(lum.length / 4))), L = 0;
  for (var t = 0; t < top.length; t++) L += top[t]; L = lum.length ? L / top.length : 0;
  // Black tint so white text reaches about 4:1 contrast: L*(1-tint) <= 0.2125. A light tint always (frosted
  // look, like the password field), at most 55% on snow or white sky.
  var tint = Math.min(0.55, Math.max(0.08, 1 - 0.2125 / Math.max(L, 0.000001)));

  // Frosted patch, with AppKit only (Core Image needs the GPU, which the sandbox blocks):
  // shrink the patch area about 30x and darken it, then scale it back up smoothly = blurred and dimmed.
  var step = Math.max(4, Math.round(size1 * 0.5)), sw = Math.max(2, Math.round(pw / step)), shh = Math.max(2, Math.round(ph / step));
  rep.size = { width: W, height: H };                       // 1 point = 1 pixel
  var src = $.NSImage.alloc.initWithSize({ width: W, height: H }); src.addRepresentation(rep);
  var small = $.NSBitmapImageRep.alloc.initWithBitmapDataPlanesPixelsWidePixelsHighBitsPerSampleSamplesPerPixelHasAlphaIsPlanarColorSpaceNameBytesPerRowBitsPerPixel(
    null, sw, shh, 8, 4, true, false, $.NSCalibratedRGBColorSpace, 0, 0);
  var sctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(small);
  $.NSGraphicsContext.saveGraphicsState; $.NSGraphicsContext.setCurrentContext(sctx);
  sctx.imageInterpolation = $.NSImageInterpolationHigh;
  src.drawInRectFromRectOperationFraction({ origin: { x: 0, y: 0 }, size: { width: sw, height: shh } },
    { origin: { x: px, y: py }, size: { width: pw, height: ph } }, $.NSCompositingOperationCopy, 1);
  $.NSColor.colorWithWhiteAlpha(0, tint).set;
  $.NSRectFillUsingOperation({ origin: { x: 0, y: 0 }, size: { width: sw, height: shh } }, $.NSCompositingOperationSourceOver);
  sctx.flushGraphics; $.NSGraphicsContext.restoreGraphicsState;
  var frost = $.NSImage.alloc.initWithSize({ width: sw, height: shh }); frost.addRepresentation(small);

  var ctx = $.NSGraphicsContext.graphicsContextWithBitmapImageRep(rep);
  $.NSGraphicsContext.saveGraphicsState; $.NSGraphicsContext.setCurrentContext(ctx);
  ctx.imageInterpolation = $.NSImageInterpolationHigh;
  // Soft edges: stack rounded rectangles, each a little smaller, so the patch fades in over `feather` pixels.
  var layers = 14, alpha = 0.28;
  for (var n = 0; n < layers; n++) {
    var inset = feather * 2 * n / (layers - 1), r = size1 * 1.2;
    $.NSGraphicsContext.saveGraphicsState;
    $.NSBezierPath.bezierPathWithRoundedRectXRadiusYRadius(
      { origin: { x: px + inset, y: py + inset }, size: { width: pw - 2 * inset, height: ph - 2 * inset } }, r, r).addClip;
    frost.drawInRectFromRectOperationFraction({ origin: { x: px, y: py }, size: { width: pw, height: ph } },
      { origin: { x: 0, y: 0 }, size: { width: sw, height: shh } }, $.NSCompositingOperationSourceOver, alpha);
    $.NSGraphicsContext.restoreGraphicsState;
  }

  // White text with a soft dark shadow, like the lock screen's clock and name.
  var fg = $.NSColor.colorWithSRGBRedGreenBlueAlpha(1, 1, 1, 0.96);
  var sh = $.NSShadow.alloc.init;
  sh.shadowColor = $.NSColor.colorWithWhiteAlpha(0, 0.45);
  sh.shadowBlurRadius = size1 * 0.35; sh.shadowOffset = { width: 0, height: 0 };
  var y = bottom;                                             // y grows upward: line 2 at the bottom, line 1 above it
  if (m2.height) { s2.drawWithRectOptionsAttributes({ origin: { x: left, y: y }, size: { width: maxW, height: m2.height } }, wrap, attrs(f2, fg, sh)); y += m2.height + gap; }
  if (m1.height) s1.drawWithRectOptionsAttributes({ origin: { x: left, y: y }, size: { width: maxW, height: m1.height } }, wrap, attrs(f1, fg, sh));
  ctx.flushGraphics; $.NSGraphicsContext.restoreGraphicsState;
  var props = $.NSDictionary.dictionaryWithObjectForKey($(0.9), $.NSImageCompressionFactor);
  return rep.representationUsingTypeProperties($.NSBitmapImageFileTypeJPEG, props).writeToFileAtomically(a[1], true) ? "ok" : "fail";
}
JSEOF

# ---------- sources ----------
# JSON fields from downloaded text (parsed inside the sandbox): jget 'jq filter' [jq args] <<< "$JSON"
jget() { local f=$1; shift; boxed $JQ -r "$@" "$f" 2>/dev/null; }

# bing_more -> load the next market's last 8 photos into BING (return 1 when all markets are loaded)
bing_more() {
  (( MI < ${#MARKETS} )) || return 1
  MI=$(( MI + 1 ))
  local BASE NAME ROW
  for ROW in ${(f)"$("${CURL[@]}" --max-time 30 "https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=8&mkt=${MARKETS[$MI]}" \
                   | jget '.images[]? | select(.urlbase | type == "string")
                           | "\(.urlbase)\t\(.copyright // "" | tostring | gsub("[\t\n\r]"; " "))"')"}; do
    BASE=${ROW%%$'\t'*}
    [[ "$BASE" =~ '^/th\?id=OHR\.[A-Za-z0-9_.-]+$' ]] || continue     # only plain Bing image ids
    NAME=${BASE##*OHR.}; NAME=${NAME%%_*}; NAME=${NAME//[^A-Za-z0-9]/}
    [[ -z "$NAME" || -n "${BGOT[$NAME]:-}" ]] && continue
    BGOT[$NAME]=1; BING+=("$NAME https://www.bing.com${BASE}_UHD.jpg"); BINFO[$NAME]=${ROW#*$'\t'}
  done
  return 0
}

# pick_bing -> newest Bing image not in history and not tried; asks markets one at a time, stops when found
pick_bing() {
  local e k i=1
  while :; do
    while (( i <= ${#BING} )); do
      e=${BING[$i]}; i=$(( i + 1 )); k=${e%% *}
      [[ -n "${TRIED[$k]:-}" ]] && continue
      seen "$k" && continue
      C_KEY=$k C_NAME=$k C_URL=${e#* } C_SRC=bing; bing_caption "$k"; return 0
    done
    bing_more || return 1
  done
}

# pick_wiki -> random Wikimedia featured picture not in history and not tried
pick_wiki() {
  local API="https://commons.wikimedia.org/w/api.php" CATS c JSON TITLE URL n EXCL INFO
  CATS=(landscapes cityscapes mountains Earth_from_space skylines waterfalls lakes beaches forests)
  EXCL=$(print -l -- ${(k)SEENSET} ${(k)TRIED} | $JQ -R -s 'split("\n") | map(select(startswith("wm:")))')
  for n in 1 2 3; do
    c=${CATS[$(( RANDOM % ${#CATS} + 1 ))]}
    JSON=$("${CURL[@]}" --max-time 30 "$API?action=query&list=categorymembers&cmtitle=Category:Featured_pictures_of_$c&cmtype=file&cmlimit=500&format=json") || continue
    TITLE=$(print -r -- "$JSON" | jget '
      [.query.categorymembers[]? | select((.pageid | type) == "number" and (.title | type) == "string")
        | select((.title | test("\\.jpe?g$"; "i")) and ((("wm:" + (.pageid|tostring)) | IN($ex[])) | not))]
      | if length == 0 then empty else .[$r % length] | "\(.pageid)\t\(.title)" end' --argjson ex "$EXCL" --argjson r $RANDOM)
    [[ "$TITLE" =~ $'^[0-9]+\t[^\n]+$' ]] || continue
    C_KEY="wm:${TITLE%%$'\t'*}"; TITLE=${TITLE#*$'\t'}
    JSON=$("${CURL[@]}" --max-time 30 -G "$API" --data-urlencode "titles=$TITLE" \
           -d action=query -d 'prop=imageinfo|coordinates' -d 'iiprop=url|extmetadata' -d iiurlwidth=3840 \
           -d 'iiextmetadatafilter=ObjectName|Artist|LicenseShortName' -d format=json) || continue
    URL=$(print -r -- "$JSON" | jget '[.query.pages[]?.imageinfo[0]? | .thumburl // .url // empty][0] // empty')
    [[ "$URL" == https://upload.wikimedia.org/* || "$URL" == https://thumb.wikimedia.org/* ]] || continue
    C_NAME=${TITLE#File:}; C_NAME=${C_NAME%.*}; C_URL=$URL C_SRC=wiki
    # caption info, optional: url, lat, lon, name, artist, license (HTML tags and entities removed)
    INFO=$(print -r -- "$JSON" | jget '.query.pages[]? | (.imageinfo[0] // {}) as $i | ($i.extmetadata // {}) as $m
      | def txt: tostring | gsub("<[^>]*>"; "") | gsub("&amp;"; "&") | gsub("&quot;"; "\"") | gsub("&#0?39;"; "'"'"'")
                 | gsub("[\t\n\r]"; " ");
      [($i.thumburl // $i.url // ""), (.coordinates[0].lat // ""), (.coordinates[0].lon // ""),
       ($m.ObjectName.value // "" | txt), ($m.Artist.value // "" | txt), ($m.LicenseShortName.value // "" | txt)]
      | map(tostring) | join("\t")' | head -1)
    local f=("${(@ps:\t:)INFO}")
    CAP1=$(wiki_title "${f[4]:-$C_NAME}")
    CAP2=$(join_dot "$(clean_text "$(geocode "${f[2]:-}" "${f[3]:-}")")" \
                    "$(clean_text "${f[5]:+© ${f[5]}${f[6]:+, ${f[6]}}}" 60)")
    return 0
  done
  return 1
}

# run_slot -> try to set an image for SLOT_NOW (exits 0 on success, returns 1 if nothing could be downloaded)
run_slot() {
  local ORDER src hash R_KEY= R_NAME= R_HASH= R_SRC=
  case "$SLOT_NOW" in
    morning) ORDER=(bing wiki) ;;   # try 1: Bing photo of the day, try 2: Wikimedia
    afternoon) ORDER=(wiki wiki) ;; # both tries: random Wikimedia
    *) print -u2 "unknown SLOT: $SLOT_NOW (use morning, afternoon or evening)"; DETAIL="unknown slot"; exit 2 ;;
  esac
  TRIED=(); BING=(); BGOT=(); MI=0
  rm -f "$PART" "$REPEAT"
  for src in $ORDER; do
    pick_$src || continue
    TRIED[$C_KEY]=1
    download "$C_URL" || continue
    hash=$DL_HASH
    if ! seen "$hash"; then install "$PART" "$C_KEY" "$C_NAME" "$hash" "$C_SRC" shown; fi   # new image -> done
    # Repeat (same picture under a new name): remember it as fallback and try again
    mark "$C_KEY" "$hash" "$C_SRC" skipped-duplicate
    mv "$PART" "$REPEAT"; R_KEY=$C_KEY R_NAME=$C_NAME R_HASH=$hash R_SRC=$C_SRC
  done
  # All tries gave repeats -> show the last one anyway
  [[ -f "$REPEAT" ]] && install "$REPEAT" "$R_KEY" "$R_NAME" "$R_HASH" "$R_SRC" shown-again
  # Morning with nothing new anywhere -> show Bing's newest image anyway
  if [[ "$SLOT_NOW" == morning ]] && { (( ${#BING} )) || bing_more; } && (( ${#BING} )) \
     && bing_caption "${BING[1]%% *}" && download "${BING[1]#* }"; then
    install "$PART" "${BING[1]%% *}" "${BING[1]%% *}" "$DL_HASH" bing shown-again
  fi
  rm -f "$PART"; return 1
}

# show_favorite -> set a picture from Favorites/ (no network). Several files rotate by day, A-Z.
# Returns 1 if the folder has no pictures.
show_favorite() {
  local f=("$FAV"/*.(jpg|jpeg|JPG|JPEG|png|PNG|heic|HEIC)(N.on))   # plain files only, sorted by name
  (( ${#f} )) || return 1
  local pick=${f[$(( $(date +%j) % ${#f} + 1 ))]}
  mark "fav:${pick:t}" "md5:$(/sbin/md5 -q "$pick")" favorite shown-favorite
  setwall "$pick"; RESULT=favorite DETAIL=${pick:t}; exit 0
}

# ---------- main ----------
# Started at 09:00, 13:00, 19:00 and at login (missed times run on wake). Decide, do it once, exit. No waiting.
now=$(date +%H:%M)
if [[ -z "${SLOT:-}${FORCE:-}" ]] && [[ "$now" < "$MORNING" || ! "$now" < "$END" ]]; then RESULT=outside-hours DETAIL="only runs 09:00-21:00"; exit 0; fi

ALL=${FORCE:+all}                                  # `next` skips slots done by hand too; the timer doesn't
st=$(state $ALL) || { init_history; st=$(state $ALL); }   # missing/unreadable file -> create or repair
read -r md ad ed <<< "$st"; md=${md:-0} ad=${ad:-0} ed=${ed:-0}

if [[ -n "${SLOT:-}" ]]; then SLOT_NOW=$SLOT                            # manual: chosen slot
elif [[ -z "${FORCE:-}" && ! "$now" < "$EVENING" ]]; then               # 19:00-21:00: only the favorite
  (( ed )) && { RESULT=nothing-due DETAIL="favorite already shown today"; exit 0; }; SLOT_NOW=evening
elif (( ! md )); then SLOT_NOW=morning                                  # no morning image yet today
elif (( ! ad )) && [[ -n "${FORCE:-}" || ! "$now" < "$AFTERNOON" ]]; then SLOT_NOW=afternoon
elif (( ! ed )) && [[ -n "${FORCE:-}" ]]; then SLOT_NOW=evening
else RESULT=nothing-due DETAIL="everything due today is done"; exit 0; fi

if [[ "$SLOT_NOW" == evening ]]; then
  show_favorite                # exits 0 when set
  RESULT=no-favorites DETAIL="Favorites/ is empty, wallpaper kept"
  exit 0                       # Favorites/ empty: keep the current wallpaper, never download in the evening
fi
# Keep the Mac awake until this run exits. At 09:00 the lid is often closed: launchd starts the job in a
# short dark wake, and without this the Mac falls asleep mid-download and the run finishes ~25 min later.
/usr/bin/caffeinate -i -w $$ &!
SCREEN=$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); var f = $.NSScreen.mainScreen.frame;
          (f.size.width / f.size.height).toFixed(4)' 2>/dev/null)
[[ "$SCREEN" =~ '^[0-9]+\.[0-9]+$' ]] || SCREEN=1.6
load_history
run_slot                       # exits 0 when an image is set
RESULT=failed DETAIL="nothing could be downloaded (network?)"
cleanup; exit 1                # network problem: nothing set, the next start (13:00 / 19:00 / login / wake) catches up

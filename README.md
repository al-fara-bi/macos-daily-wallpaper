# daily-image: three wallpapers a day

Sets three photos per day as the macOS desktop wallpaper (also shown on the lock screen),
inside the working window **09:00–21:00**. Uses only tools built into macOS 15+ (curl, jq, sips,
sandbox-exec, osascript). No dependencies.

| Slot | From | Try 1 | Try 2 |
|---|---|---|---|
| **morning** | 09:00 | Bing Image of the Day | Wikimedia (random) |
| **afternoon** | 13:00 | Wikimedia (random) | Wikimedia (random) |
| **evening** | 19:00 | Your favorite from `Favorites/`, **no downloading** | n/a |

Downloads happen only at 09:00 and 13:00. New photos avoid any photo shown among the last 300,
and the newest 10 downloaded files are kept on disk.

## Install

```sh
git clone https://github.com/al-fara-bi/macos-daily-wallpaper.git daily-image
cd daily-image && ./install.sh
```

`install.sh` copies the command and job into `~/.local/bin`, writes the launchd job and
starts it. Nothing runs from the repo, so you can move or delete the clone afterwards. Make sure
`~/.local/bin` is on your `PATH`. After editing the code, run `./install.sh` again.
To uninstall: `daily-image stop`, then delete `~/Library/LaunchAgents/com.user.dailyimage.plist`
and `~/.local/bin/daily-image*`.

## Quick start

```sh
daily-image help           # everything it can do
daily-image status         # is it running, what's shown today
daily-image fav            # save the picture showing now to favorites
```

| Command | What it does |
|---|---|
| `daily-image next` | Get the next picture now (the next slot not done today) |
| `daily-image show morning` | Get a Bing photo now |
| `daily-image show afternoon` | Get a Wikimedia photo now |
| `daily-image show evening` | Show your favorite now |
| `daily-image open` | Open the pictures folder in Finder |
| `daily-image fav` | Save the picture showing now to favorites |
| `daily-image fav FILE` | Save any picture (jpg, jpeg, png, heic) |
| `daily-image fav --list` | List favorites |
| `daily-image history [N]` | Last N pictures as a table (default 10) |
| `daily-image repeats` | Pictures that were skipped or shown again |
| `daily-image forget` | Clear the history (asks first, keeps a backup) |
| `daily-image log [DAYS]` | Every run of the job (default last 10 days) and runs per day |
| `daily-image status` | Job state, current wallpaper, today's three slots |
| `daily-image stop` | Stop the automatic changes |
| `daily-image start` | Start or restart the automatic changes |
| `daily-image test` | Dry run in a temp folder; your wallpaper and history aren't touched |
| `daily-image docs` | Open this file on GitHub |

## Run log

Every run of the job adds one line to `~/Library/Logs/daily-image.log`, including runs that
do nothing. Lines older than 10 days are removed. `daily-image log` shows it with a per-day summary:

```
DATE       START     END       TOOK     BY      SLOT       RESULT         DETAIL
2026-12-02 09:00:04  09:00:07  3.1s     timer   morning    downloaded     Bing: SomeBeach
2026-12-02 13:00:02  13:00:31  29s      timer   afternoon  downloaded     Wikimedia: Lake_Bled
2026-12-02 19:00:01  19:00:01  0.1s     timer   evening    favorite       BrooklynBridgeAtNight.jpg
2026-12-02 21:48:00  21:48:05  5.0s     manual  afternoon  downloaded     Wikimedia: Porto_Covo

Runs per day:
  2026-12-02   4 runs  (timer 3, manual 1)  downloaded 3, favorite 1
```

| Column | Meaning |
|---|---|
| `TOOK` | Run time: `0.4s`, `12s`, `2m05s`, `1h03m`. A run that spans sleep counts the sleep too. |
| `BY` | `timer` = launchd (09:00, 13:00, 19:00, login, wake; it passes `--timer`) · `manual` = a `daily-image` command |
| `RESULT` | `downloaded` · `repeat` (shown again, nothing new found) · `favorite` · `nothing-due` · `outside-hours` · `no-favorites` · `failed` |

Test runs (`DAILY_DIR=...`) log to `run.log` in their own folder instead.

## Favorites (evening)

- Folder: `~/Pictures/DailyImages/Favorites/`. Put `.jpg`, `.jpeg`, `.png` or `.heic` files there.
- **`daily-image fav`** copies the picture showing now into the folder. `daily-image fav FILE` adds any
  picture, and `daily-image fav --list` lists them.
- One file: it's shown every evening. Several files: they rotate one per day, in A–Z order.
- Empty folder: the evening slot does nothing, and the afternoon photo stays up. It never downloads.
- The script never deletes or changes files in this folder. Cleanup only touches the main folder.

## Files

The repo is only for the code. `install.sh` copies it to where it runs:

```
daily-image/  (this repo)                      installed to
    bin/daily-image                       ->   ~/.local/bin/daily-image      the command you type
    bin/daily-image.sh                    ->   ~/.local/bin/daily-image.sh   the scheduled job
    README.md                                  this doc (`daily-image docs` opens it on GitHub)
    launchd/com.user.dailyimage.plist.template
                                          ->   ~/Library/LaunchAgents/com.user.dailyimage.plist
    install.sh                                 does the copying (run it again after editing)
~/Library/Logs/daily-image.log                 run log, last 10 days (see "Run log")
~/Pictures/DailyImages/
    YYYYMMDD-HHMM_Name.jpg                     downloaded pictures (newest 10 kept)
    Favorites/                                 your evening pictures (never deleted)
    history.json                               last 300 pictures (see below)
```

## When it changes the wallpaper

launchd starts the script only in these cases (no repeating timer):

| Trigger | Covers |
|---|---|
| **09:00, 13:00 and 19:00** (`StartCalendarInterval`) | The three slots. If the Mac is **asleep** then, launchd runs it on wake. |
| **At login** (`RunAtLoad`) | The Mac was **shut down** at 09:00 / 19:00. |

Each run takes a few seconds and exits. It never waits or retries:

1. Outside 09:00–21:00: exit.
2. 19:00–21:00: set the **evening** favorite if it isn't set yet today, otherwise exit. Nothing else runs then.
3. No morning image yet today: set the **morning** image, exit.
4. After 13:00, with no afternoon image yet today: set the **afternoon** image, exit.
5. Otherwise: exit.
6. **Network error:** nothing is set, exit. The next start (13:00, 19:00, login or wake) catches up.

"Set today" means set **by the timer**. Pictures you get by hand (`daily-image show …`) don't count,
so the 09:00, 13:00 and 19:00 runs still change the wallpaper after them. `daily-image next` is the
exception: it skips slots done either way, so running it again moves on to the next slot.

While it downloads, the job holds `caffeinate -i`, so a Mac that woke briefly with the lid closed
doesn't fall back asleep mid-download. A connection that stalls anyway (no connect in 15s, or under
1 KB/s for 20s) is dropped and retried instead of waiting out the 3-minute limit.

Examples:
- **Lid opened at 10:30:** the missed 09:00 run starts on wake, and you get the Bing photo.
- **Mac opened at 14:00:** you get the morning photo. The afternoon one is skipped that day, and the favorite comes at 19:00.
- **Mac turned on at 19:30:** you get the favorite straight away, and no downloads happen.

## How an image is chosen

- **Bing:** it asks for the last 8 photos of the day (`HPImageArchive.aspx?format=js&idx=0&n=8&mkt=…`)
  one country at a time (US, UK, CA, AU, IN, DE, FR, JP, CN, ES, IT, BR), newest first, and
  **stops at the first one not in history**. Usually that takes 1 request. Bing adds about
  1 new photo per day.
- **Wikimedia:** it picks a **random** category (landscapes, cityscapes, mountains,
  Earth_from_space, skylines, waterfalls, lakes, beaches, forests), then a random Featured
  Picture JPEG not in history, 3840px wide.
- Names already in history are skipped before downloading. After downloading, the content hash
  is checked as well. If it's the same picture under a new name, it's recorded as
  `skipped-duplicate` and the next try runs.
- **If both tries were repeats,** the last one is shown anyway (`shown-again`).
- **Morning with nothing new at all:** it shows Bing's newest photo anyway.

It uses only built-in macOS tools: curl, jq, sips, sandbox-exec, osascript and md5.

## Caption

Each downloaded picture gets a caption in the bottom-left corner:

```
Emperor penguins                                        name (bold)
Queen Maud Land, Antarctica  ·  © Stefan Christmann     place  ·  photographer
```

| Part | Bing | Wikimedia |
|---|---|---|
| Name | subject from the photo's description | the file's title, without catalog numbers like `-- 2016 -- 5167` |
| Place | place and country from the description | the photo's GPS turned into "city, region, country" by [OpenStreetMap](https://nominatim.openstreetmap.org) (only the photo's coordinates are sent, one request per picture) |
| Credit | photographer (agency left out) | author and license, e.g. `© Martin St-Amant, CC BY 3.0` |

- **macOS lock-screen style:** always white text, like the clock and login text, on a soft frosted
  patch: the picture just behind the text is blurred and darkened, with faded edges. The rest of the
  picture is untouched.
- **Readable on any picture:** it measures the brightest parts under the text and darkens the patch
  only as much as needed for about 4:1 contrast. Dark pictures get a barely visible 8%, and snow or
  white sky gets at most 55%.
- **Clear of the login box:** long text wraps within 36% of the screen width, so it never runs under
  the user name and password field in the middle of the lock screen.
- **Never cut off:** macOS crops the picture to fill the screen, so the caption goes in the bottom-left
  of the part your screen actually shows (also on wide panoramas).
- **Every part is optional:** a missing place, credit or name is just left out. With no second line
  only the name is shown, with no name there's no caption, and if drawing the caption fails the
  picture is set without one. A caption problem never stops the picture.
- Favorites are copies of these files, so `daily-image fav` keeps the caption. Pictures added by hand
  (`daily-image fav FILE`) are copied as they are.

## Security: what if Bing or Wikimedia is hacked?

Assume a source is compromised and sends a file built to attack the computer instead of a photo.
The downloaded bytes **never reach the wallpaper system or any normal program**:

1. **Download:** HTTPS only, redirects are never followed, max 40 MB. Bing image IDs must match
   `^/th?id=OHR.[A-Za-z0-9_.-]+$`. Wikimedia URLs must be on `upload.wikimedia.org`.
2. **Signature check:** the file must start with the JPEG signature `FF D8 FF`.
3. **Sandbox:** everything that *parses* downloaded data (`sips` for images, `jq` for the JSON
   replies) runs under `sandbox-exec` with a deny-by-default profile:
   - no network
   - no reading your files, can only read system libraries
   - can write only to the temporary `~/Pictures/DailyImages/.work` folder
   - can't start other programs
   - max 60 s CPU

   If the image decoder were exploited, the attacker would be stuck inside this box.
4. **Size check:** 800×600 to 12000×12000 and ≤ 50 megapixels. This blocks "decompression bombs".
5. **Raw pixels:** inside the sandbox the image is decoded to a plain 24-bit BMP. The script then
   checks its header strictly: 54-byte header, uncompressed, exact width/height, exact file size.
   Raw pixels can't carry an exploit.
6. **Fresh JPEG:** a new JPEG is encoded from those checked pixels, again inside the sandbox. All
   metadata, comments and hidden data from the download are gone. Only this clean file is
   saved and set as the wallpaper.

7. **Caption:** drawn on that fresh JPEG by a small built-in script (`osascript`, JavaScript), also
   inside the sandbox. Caption text from Bing/Wikimedia/OpenStreetMap is cleaned first: control
   characters removed, max 80 characters per part. If the caption step fails, the picture is kept without it.

Anything that fails steps 1–6 is thrown away, and the next try runs.

Remaining trust: `curl` (TLS/HTTP) and the shell itself talk to the network outside the sandbox.
These are the most hardened parts and only handle bytes, not images.

## history.json

```json
{
  "version": 1,
  "items": [
    { "key": "SunsetPoint", "hash": "md5:5870…", "source": "bing", "slot": "morning",
      "by": "timer", "status": "shown", "time": "2026-11-26T09:00:04+0000" }
  ]
}
```

| Field | Meaning |
|---|---|
| `key` | Image ID: Bing name (`SunsetPoint`), `wm:<pageid>` for Wikimedia, or `fav:<file>` for a favorite |
| `hash` | `md5:` of the file content, which catches the same picture under a new name |
| `source` | `bing`, `wiki` or `favorite` |
| `slot` | `morning`, `afternoon` or `evening`. Older entries have none, and before 2026-12-02 `evening` meant Wikimedia. |
| `by` | `timer` (launchd) or `manual` (a `daily-image` command). Only `timer` entries mark a slot as done for the timer. Older entries have none and count as `timer`. |
| `status` | `shown-favorite` = evening favorite set · `shown` = new image set · `skipped-duplicate` = downloaded but already seen · `shown-again` = repeat shown because nothing new was found |
| `time` | When it happened (local time) |

Newest entries are at the end. If the same key appears again, its entry moves to the end.
It keeps the last 300 entries.

How the script keeps the file safe:
- Every write goes to a temp file, is checked against the format, and only then replaces `history.json`.
- If `history.json` is damaged, it's renamed to `history.json.broken-DATE` and a fresh history
  is started.

## Settings (top of the script)

| Variable | Default | Meaning |
|---|---|---|
| `MORNING` | `09:00` | Morning slot starts (Bing) |
| `AFTERNOON` | `13:00` | Afternoon slot starts (Wikimedia) |
| `EVENING` | `19:00` | Evening slot starts (favorite, no download) |
| `END` | `21:00` | No changes at or after this |
| `KEEP` | `10` | Image files kept on disk |
| `HISTORY` | `300` | Images remembered as "already shown" |

If you change `MORNING` / `AFTERNOON` / `EVENING`, also change the three `Hour` values in
`launchd/com.user.dailyimage.plist.template`, then run `./install.sh` again.

Environment overrides for `daily-image.sh` (the `daily-image` commands set these for you):

| Variable | Effect |
|---|---|
| `FORCE=1` | Ignore time rules; run the next slot not done today |
| `SLOT=morning` / `afternoon` / `evening` | Run that slot now |
| `NOWALL=1` | Don't change the wallpaper |
| `DAILY_DIR=/some/dir` | Use another folder (with its own history) |

## Commands without the `daily-image` command

The `daily-image` command just wraps these, if you ever need them directly:

```sh
JOB=~/.local/bin/daily-image.sh
FORCE=1 $JOB                                       # daily-image next
SLOT=afternoon $JOB                                # daily-image show afternoon
DAILY_DIR=$(mktemp -d) NOWALL=1 FORCE=1 $JOB       # daily-image test
jq '.items[-10:]' ~/Pictures/DailyImages/history.json                     # daily-image history
launchctl print gui/$(id -u)/com.user.dailyimage | grep 'last exit'       # daily-image status
launchctl bootout   gui/$(id -u) ~/Library/LaunchAgents/com.user.dailyimage.plist   # daily-image stop
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.user.dailyimage.plist   # daily-image start
```

## Notes

- **"It showed the same image again" (2026-11-25):** yesterday's photo was **TrailCedars**
  (boardwalk through a cedar forest). That afternoon's was **MelbourneRedwoods** (looking up at
  redwoods). They're different photos with the same forest theme.
- **Spaces:** on macOS 14+ each Space (virtual desktop) has its own wallpaper, and the script
  changes only the active one.
- The script logs nothing by default. To debug, add `StandardOutPath` / `StandardErrorPath`
  keys to the plist.
- **Cleanup:** it deletes only plain files named like `20261125-1955_Name.jpg` inside the image
  folder. Other files there are never touched.
- The md5 hash (of the original download) is only for spotting repeats, not for security.
- **Real paths:** the job resolves its folder to the real path (`/var` -> `/private/var`), because the
  sandbox only matches real paths. Before 2026-12-01 a test folder under `/var/folders` failed silently.
- **Bing unreachable:** if a network or DNS filter blocks www.bing.com, the morning slot falls back
  to Wikimedia automatically.

# SnoopTV

Live TV on iPhone, with recording limited only by free storage. iOS 17 or later.

- **Channels** from any `.m3u` / `.m3u8` list: a link, a file, the clipboard, or "open in SnoopTV". A link to one stream works too. Free public lists can be added with a tap.
- **Record now**, for a set time or until you stop it. Several channels at once, and you can watch a recording from the start while it's still going.
- **Scheduled recordings** from the TV guide or by time: once, daily, Monday to Friday, or weekly, with extra minutes at each end.
- **Pause and rewind** live TV.
- **Guide** with now and next, a week of listings and programme search (XMLTV).
- **Save as MP4** without re-encoding, or an exact `.ts` copy.

## How scheduled recordings work

iOS doesn't let apps start themselves at a set time. SnoopTV stays running in the background instead (standby), so recordings start with the phone locked or another app open. If it has been swiped away or the phone restarted, a reminder appears two minutes before the start; tapping it opens SnoopTV, which then records.

## Limits

- Encrypted channels can be watched if iOS can play them, but not recorded.
- Only HLS (`.m3u8`) streams. DASH (`.mpd`) and raw MPEG-TS links won't play.
- If a channel changes picture format part-way through (adverts can do this), the MP4 is split into numbered files. The `.ts` copy stays whole.

## Code

- `Sources/Core`: playlists, HLS, the recorder, schedules and the guide. Runs on Linux too; test with `Tests/run.sh`.
- `Sources/Native`: MP4 export (FFmpeg libraries, LGPL) and gzip.
- `Sources/App`, `Sources/Views`: the app.

GitHub Actions builds an unsigned `SnoopTV.ipa` and publishes it to Releases from `main`. Install with LiveContainer, Sideloadly or AltStore.

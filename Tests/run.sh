#!/bin/bash
# Builds the engine and tests it against live test channels made with ffmpeg.
# Needs swiftc, ffmpeg, python3, libavformat-dev, zlib1g-dev.
set -e
cd "$(dirname "$0")/.."
W=${WORK:-/tmp/snooptv-test}; rm -rf "$W"; mkdir -p "$W/www/live" "$W/www/split" "$W/www/other" "$W/out"
cp -r "${SAMPLES:-/nonexistent}" "$W/samples" 2>/dev/null || true
for f in Gunzip Export; do gcc -Wall -Wextra -O1 -g -fsanitize=address -fno-omit-frame-pointer -c Sources/Native/$f.c -o "$W/$f.o"; done
swiftc -swift-version 5 -sanitize=address -import-objc-header Sources/Native/SnoopNative.h Sources/Core/*.swift Tests/main.swift "$W"/*.o \
  -lavformat -lavcodec -lavutil -lz -o "$W/test"
PIDS=()
trap 'kill "${PIDS[@]}" 2>/dev/null || true' EXIT
gen() { ffmpeg -loglevel error -re -f lavfi -i "testsrc2=s=$1:r=25" -f lavfi -i "sine=440:r=48000" -c:v libx264 -preset ultrafast -bf 2 -g 50 -pix_fmt yuv420p -c:a aac "${@:2}" & PIDS+=($!); }
L=(-f hls -hls_time 2 -hls_list_size 5 -hls_flags delete_segments+omit_endlist)
gen 640x360 "${L[@]}" "$W/www/live/index.m3u8"; FIRST=$!
gen 1280x720 "${L[@]}" "$W/www/other/index.m3u8"
gen 640x360 -map 0:v -map 1:a -f hls -hls_time 2 -hls_list_size 5 -hls_segment_type fmp4 -master_pl_name master.m3u8 \
  -var_stream_map "v:0,agroup:snd a:0,agroup:snd,default:yes" -hls_fmp4_init_filename 'init_%v.mp4' "$W/www/split/s%v.m3u8"
printf '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n#EXTINF:2,\na.ts\n' > "$W/www/enc.m3u8"
echo '<html>' > "$W/www/page.html"
(cd "$W/www" && exec python3 -m http.server 8765 >/dev/null 2>&1) & PIDS+=($!)
sleep 9
# Outage: the channel dies, then comes back with its numbering restarted
( sleep 14; kill $FIRST; sleep 3; rm -f "$W/www/live/"*; exec ffmpeg -loglevel error -re -f lavfi -i "testsrc2=s=640x360:r=25" -f lavfi -i "sine=440:r=48000" \
   -c:v libx264 -preset ultrafast -bf 2 -g 50 -pix_fmt yuv420p -c:a aac "${L[@]}" "$W/www/live/index.m3u8" -t 60 ) & PIDS+=($!)
ASAN_OPTIONS=detect_leaks=0 "$W/test" "$W/out" http://localhost:8765 || R=1
for f in "$W"/out/*.mp4; do
  echo "$(basename "$f"): $(ffprobe -v error -show_entries stream=codec_name,width,duration,nb_frames -of compact=p=0 "$f" | tr '\n' ' ')"
  ffmpeg -v error -i "$f" -f null - 2>&1 | head -5
done
ffprobe -v error -allowed_extensions ALL -show_entries format=duration -of compact "$W/out/ts/index.m3u8" || true
exit ${R:-0}

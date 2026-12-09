#!/bin/zsh
# Re-captures the real TwitchDownloaderCLI output used by the ProgressParser/JobQueue tests.
# Run from the project root after upgrading bin/TwitchDownloaderCLI:
#   Scripts/capture-fixtures.sh
# Downloads ~10 MB into a temp folder (deleted afterwards). Network required.
set -u
ROOT=${0:A:h:h}
CLI="$ROOT/bin/TwitchDownloaderCLI"
FF=${FFMPEG:-/opt/homebrew/bin/ffmpeg}
CLIP=BashfulHelpfulSalamanderPrimeMe   # XBOX "Breathtaking", 23 s
VOD=436785577                          # XBOX E3 2019 Briefing
DEAD=NurturingCalmHamburgerVoHiYo      # deleted clip → CLI crashes (exit 134)
WORK=$(mktemp -d)
M=$WORK/media R=$WORK/raw
mkdir -p $M $R
cd $M
cap() { local name=$1; shift; "$@" > $R/$name.stdout.txt 2> $R/$name.stderr.txt < /dev/null; echo "$name exit=$?"; }

cap clipdownload          $CLI clipdownload --id $CLIP --output $M/clip.mp4 --quality 720p --ffmpeg-path $FF --collision Overwrite --banner=false
cap clipdownload-exists   $CLI clipdownload --id $CLIP --output $M/clip.mp4 --quality 720p --ffmpeg-path $FF --collision Exit --banner=false
cap clipdownload-rename   $CLI clipdownload --id $CLIP --output $M/clip.mp4 --quality 720p --ffmpeg-path $FF --collision Rename --banner=false
cap clipdownload-badid    $CLI clipdownload --id 'not a url!!' --output $M/bad.mp4 --ffmpeg-path $FF --collision Overwrite --banner=false
cap clipdownload-dead     $CLI clipdownload --id $DEAD --output $M/dead.mp4 --ffmpeg-path $FF --collision Overwrite --banner=false
cap clipdownload-noffmpeg env PATH=/usr/bin:/bin $CLI clipdownload --id $CLIP --output $M/noff.mp4 --ffmpeg-path /nonexistent/ffmpeg --collision Overwrite --banner=false
cap videodownload         $CLI videodownload --id $VOD --output $M/vod.mp4 --quality 360p30 --beginning 60s --ending 75s --ffmpeg-path $FF --collision Overwrite --banner=false
cap videodownload-audio   $CLI videodownload --id $VOD --output $M/vod.m4a --beginning 60s --ending 70s --ffmpeg-path $FF --collision Overwrite --banner=false
# The app's compress step: FFmpegArgumentBuilder.compress (Balanced) on the VOD above, and on a missing input.
FFIN=(-hide_banner -nostdin -nostats -loglevel info -progress pipe:1 -y -hwaccel videotoolbox)
FFOUT=(-map 0:v:0 -map '0:a?' -map_metadata 0 -c:v hevc_videotoolbox -q:v 55 -tag:v hvc1 -c:a copy)
cap ffmpeg-compress         $FF $FFIN -i $M/vod.mp4 $FFOUT $M/vod.compressing.mp4
cap ffmpeg-compress-missing $FF $FFIN -i $M/missing.mp4 $FFOUT $M/missing.compressing.mp4
cap chatdownload          $CLI chatdownload --id $VOD --output $M/chat.json --beginning 3059s --ending 3119s --embed-images --collision Overwrite --banner=false
cap chatdownload-txt      $CLI chatdownload --id $VOD --output $M/chat.txt --beginning 3059s --ending 3119s --collision Overwrite --banner=false
cap chatdownload-html     $CLI chatdownload --id $CLIP --output $M/chat.html --collision Overwrite --banner=false
cap chatrender            $CLI chatrender --input $M/chat.json --output $M/chat.mp4 --chat-width 350 --chat-height 600 --framerate 30 --font-size 12 --background-color '#111111' --ffmpeg-path $FF --collision Overwrite --banner=false
cap info-clip             $CLI info --id $CLIP --format Raw --banner=false --log-level None
cap info-vod              $CLI info --id $VOD --format Raw --banner=false --log-level None
cap info-dead             $CLI info --id $DEAD --format Raw --banner=false

python3 -I "$ROOT/Scripts/sanitize_fixtures.py" $R "$ROOT/Twitch DownloaderTests/Fixtures" $M
rm -rf $WORK
echo "Update Fixture.exitCodes in Twitch DownloaderTests/Support/Fixtures.swift if any exit code changed."

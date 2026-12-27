
#!/usr/bin/env bash

set -uo pipefail

# ==============================
# CONFIGURATION
# ==============================

# Extension to search for. Can be overridden with the first argument.
EXT="${1:-mkv}"

# Encoding settings
PRESET="medium"
CRF="26"
AUDIO_BITRATE="160k"

# Search one level above the directory where the script is executed
ROOT="$(cd .. && pwd)"

# Normalize extension
EXT="${EXT#.}"

# ==============================
# DEPENDENCIES
# ==============================

if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "ERROR: ffmpeg is not installed."
    exit 1
fi

if ! command -v ffprobe >/dev/null 2>&1; then
    echo "ERROR: ffprobe is not installed."
    exit 1
fi

# ==============================
# SEARCH FILES
# ==============================

echo "======================================"
echo "  Movie Compression"
echo "======================================"
echo "Search root : $ROOT"
echo "Extension   : .$EXT"
echo "Codec       : H.265 (x265)"
echo "CRF         : $CRF"
echo "Preset      : $PRESET"
echo "======================================"
echo

mapfile -d '' FILES < <(
    find "$ROOT" -type f -iname "*.$EXT" -print0
)

TOTAL=${#FILES[@]}

if (( TOTAL == 0 )); then
    echo "No .$EXT files found."
    exit 0
fi

echo "Found $TOTAL file(s)."
echo

# ==============================
# PROCESS FILES
# ==============================

SUCCESS=0
FAILED=0
CURRENT=0

for INPUT in "${FILES[@]}"; do

    ((CURRENT+=1))

    DIR="$(dirname "$INPUT")"
    NAME="$(basename "$INPUT")"

    # Temporary output in the same directory
    TEMP="$DIR/.${NAME}.compressed.tmp.mkv"

    echo "======================================"
    echo "[$CURRENT/$TOTAL] Processing:"
    echo "$NAME"
    echo "======================================"

    # Remove a stale temporary file from a previous failed run
    rm -f -- "$TEMP"

    # Get original duration in seconds
    DURATION=$(
        ffprobe -v error \
            -show_entries format=duration \
            -of default=noprint_wrappers=1:nokey=1 \
            "$INPUT"
    )

    if [[ -z "$DURATION" ]]; then
        echo "ERROR: Could not read video duration."
        ((FAILED+=1))
        continue
    fi

    echo "Duration: ${DURATION}s"
    echo "Starting encoding..."
    echo

    # ==============================
    # FFMPEG ENCODING
    # ==============================

    ffmpeg -y -hide_banner \
        -i "$INPUT" \
        -map 0:v:0 \
        -map 0:a? \
        -map 0:s? \
        -c:v libx265 \
        -preset "$PRESET" \
        -crf "$CRF" \
        -c:a aac \
        -b:a "$AUDIO_BITRATE" \
        -ac 2 \
        -c:s copy \
        -progress pipe:1 \
        -nostats \
        "$TEMP" 2>&1 |
    while IFS= read -r LINE; do

        if [[ "$LINE" == out_time_ms=* ]]; then

            TIME_US="${LINE#out_time_ms=}"

            if [[ "$TIME_US" =~ ^[0-9]+$ ]]; then

                PERCENT=$(
                    awk -v t="$TIME_US" -v d="$DURATION" \
                        'BEGIN {
                            if (d > 0) {
                                p = (t / (d * 1000000)) * 100
                                if (p > 100) p = 100
                                printf "%.1f", p
                            } else {
                                print 0
                            }
                        }'
                )

                printf "\rProgress: %s%%" "$PERCENT"
            fi

        elif [[ "$LINE" == progress=end ]]; then
            printf "\rProgress: 100.0%%\n"
        fi

    done

    # Check FFmpeg exit status
    if (( PIPESTATUS[0] != 0 )); then
        echo
        echo "ERROR: Encoding failed."
        echo "Original preserved: $INPUT"
        rm -f -- "$TEMP"
        ((FAILED+=1))
        continue
    fi

    echo
    echo "Encoding finished."
    echo "Validating output..."

    # ==============================
    # VALIDATE OUTPUT
    # ==============================

    if [[ ! -s "$TEMP" ]] ||
       ! ffprobe -v error "$TEMP" >/dev/null 2>&1; then

        echo "ERROR: Output validation failed."
        echo "Original preserved: $INPUT"
        rm -f -- "$TEMP"
        ((FAILED+=1))
        continue
    fi

    # ==============================
    # REPLACE ORIGINAL
    # ==============================

    ORIGINAL_SIZE=$(stat -c%s "$INPUT")
    COMPRESSED_SIZE=$(stat -c%s "$TEMP")

    echo "Original size   : $((ORIGINAL_SIZE / 1024 / 1024)) MB"
    echo "Compressed size : $((COMPRESSED_SIZE / 1024 / 1024)) MB"

    if (( COMPRESSED_SIZE >= ORIGINAL_SIZE )); then
        echo "WARNING: Compressed file is not smaller."
    fi

    # Replace original with compressed file
    if mv -f -- "$TEMP" "$INPUT"; then
        echo "SUCCESS: Original replaced."
        ((SUCCESS+=1))
    else
        echo "ERROR: Could not replace original."
        rm -f -- "$TEMP"
        ((FAILED+=1))
    fi

    echo

done

# ==============================
# SUMMARY
# ==============================

echo "======================================"
echo "  Compression Summary"
echo "======================================"
echo "Total files : $TOTAL"
echo "Successful  : $SUCCESS"
echo "Failed      : $FAILED"
echo "======================================"

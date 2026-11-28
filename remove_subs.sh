#!/bin/bash
trap '' PIPE

SEARCH_DIR="${1:-/media}"
WEBHOOK_URL="${DISCORD_WEBHOOK}"
DELETE_EXTERNAL="${DELETE_EXTERNAL_SUBS:-false}"
CURRENT_TEMP=""

cleanup() {
    if [ -n "$CURRENT_TEMP" ] && [ -f "$CURRENT_TEMP" ]; then
        rm -f "$CURRENT_TEMP"
    fi
    exit 143
}
trap cleanup SIGTERM SIGINT

t_echo() {
    echo "[$(date +'%d-%m-%Y %H:%M:%S')] $1"
}

LANG_ENV="${LANG:-nl}"
if [[ "${LANG_ENV,,}" == *"nl"* ]]; then
    S_SEARCH="🔍 Zoeken naar video's in"
    S_FOUND="📁 Bestanden gevonden:"
    S_SCAN="👀 [SCAN]"
    S_MATCH="       -> 🎯 [MATCH] Ondertiteling gevonden! Starten met strippen ✂️..."
    S_SUCCES="       -> ✅ [SUCCES] Ondertiteling verwijderd. Bestand overschreven 🎬."
    S_FOUT="       -> ❌ [FOUT] Iets ging mis. Origineel blijft behouden."
    S_SKIP="       -> ⏭️ [SKIP] Geen ingebakken ondertiteling."
    S_EXT_DEL="🗑️ Losse ondertitelbestanden (.srt/.ass/.ssa/.sub/.idx/.vtt) opruimen..."
    S_KLAAR="🎉 Klaar met scannen en strippen!"
    S_DISCORD="✅ Het scannen en strippen in de map \`$SEARCH_DIR\` is succesvol afgerond!"
    S_UPDATE_TITLE="🎬 **SUB-GONE Voortgang** 🍿"
    S_UPDATE_MSG="⏳ **Update:** %d bestanden verwerkt. Nog %d te gaan!"
else
    S_SEARCH="🔍 Searching for videos in"
    S_FOUND="📁 Files found:"
    S_SCAN="👀 [SCAN]"
    S_MATCH="       -> 🎯 [MATCH] Subtitles found! Starting stripping ✂️..."
    S_SUCCES="       -> ✅ [SUCCESS] Subtitles removed. File overwritten 🎬."
    S_FOUT="       -> ❌ [ERROR] Something went wrong. Original kept."
    S_SKIP="       -> ⏭️ [SKIP] No embedded subtitles."
    S_EXT_DEL="🗑️ Cleaning up external subtitle files (.srt/.ass/.ssa/.sub/.idx/.vtt)..."
    S_KLAAR="🎉 Finished scanning and stripping!"
    S_DISCORD="✅ Scanning and stripping in folder \`$SEARCH_DIR\` completed successfully!"
    S_UPDATE_TITLE="🎬 **SUB-GONE Progress** 🍿"
    S_UPDATE_MSG="⏳ **Update:** %d files processed. %d left to go!"
fi

t_echo "$S_SEARCH $SEARCH_DIR..."
t_echo "---------------------------------------------------"

# Optioneel: verwijder ook losse ondertitelbestanden als DELETE_EXTERNAL_SUBS=true
if [[ "${DELETE_EXTERNAL,,}" == "true" ]]; then
    t_echo "$S_EXT_DEL"
    find "$SEARCH_DIR" -type d \( -iname "Featurettes" -o -iname "Extras" -o -iname "Trailers" \) -prune \
        -o -type f \( -iname "*.srt" -o -iname "*.ass" -o -iname "*.ssa" -o -iname "*.sub" -o -iname "*.idx" -o -iname "*.vtt" \) \
        -delete
fi

# Stap 1: Scan alle gangbare videoformaten en negeer oude _temp bestanden
mapfile -t files < <(
    find "$SEARCH_DIR" \
        -type d \( -iname "Featurettes" -o -iname "Extras" -o -iname "Trailers" \) -prune \
        -o -type f \( -iname "*.mkv" -o -iname "*.mp4" -o -iname "*.m4v" -o -iname "*.mov" -o -iname "*.avi" -o -iname "*.ts" -o -iname "*.webm" \) \
        ! -name "*_temp.*" -print | sort
)
TOTAL_FILES="${#files[@]}"

t_echo "$S_FOUND $TOTAL_FILES"
t_echo "---------------------------------------------------"

COUNT=0

# Stap 2: Loop door alle gevonden bestanden
for file in "${files[@]}"; do
    [ -z "$file" ] && continue

    ((COUNT++))
    t_echo "$S_SCAN [$COUNT/$TOTAL_FILES] $file"

    SUBS=$(ffprobe -v error -probesize 100M -analyzeduration 100M -select_streams s -show_entries stream=index -of csv=p=0 "$file" 2>/dev/null)

    if [ -n "$SUBS" ]; then
        t_echo "$S_MATCH"
        ext="${file##*.}"
        ext_lower="${ext,,}"
        temp_file="${file%.*}_temp.${ext}"
        CURRENT_TEMP="$temp_file"
        SUCCESS=false
        OUTPUT=""

        if [ "$ext_lower" = "mkv" ]; then
            # mkvmerge is veel betrouwbaarder voor MKV en verwijdert ook ASS-lettertypes
            OUTPUT=$(mkvmerge -q -o "$temp_file" --no-subtitles --no-attachments "$file" 2>&1)
            EXIT_CODE=$?
            # Exit code 0 = perfect, 1 = geslaagd met waarschuwingen, 2 = echte fout
            if { [ "$EXIT_CODE" -eq 0 ] || [ "$EXIT_CODE" -eq 1 ]; } && [ -s "$temp_file" ]; then
                SUCCESS=true
            fi
        else
            # -map 0:V (alle echte video) -map 0:a? (alle audio) zonder subtitles/data streams
            OUTPUT=$(ffmpeg -nostdin -probesize 100M -analyzeduration 100M -fflags +genpts \
                -i "$file" -map 0:V -map 0:a? -c copy -sn \
                -max_muxing_queue_size 9999 "$temp_file" -y -loglevel error 2>&1)
            EXIT_CODE=$?
            if [ "$EXIT_CODE" -eq 0 ] && [ -s "$temp_file" ]; then
                SUCCESS=true
            fi
        fi

        if [ "$SUCCESS" = true ]; then
            mv -f "$temp_file" "$file"
            CURRENT_TEMP=""
            chown 99:100 "$file" 2>/dev/null
            chmod 0666 "$file" 2>/dev/null
            t_echo "$S_SUCCES"
        else
            t_echo "$S_FOUT"
            if [ -n "$OUTPUT" ]; then
                CLEAN_ERR=$(echo "$OUTPUT" | tr '\n' ' ' | cut -c1-300)
                t_echo "       -> 🔎 Details: $CLEAN_ERR"
            fi
            rm -f "$temp_file"
            CURRENT_TEMP=""
        fi
    else
        t_echo "$S_SKIP"
    fi

    # Stap 3: Discord voortgangsupdate per 100 bestanden
    if (( COUNT % 100 == 0 )) && [ "$COUNT" -lt "$TOTAL_FILES" ]; then
        REMAINING=$((TOTAL_FILES - COUNT))
        if [ -n "$WEBHOOK_URL" ]; then
            MSG=$(printf "$S_UPDATE_MSG" "$COUNT" "$REMAINING")
            curl -s -H "Content-Type: application/json" \
                 -X POST \
                 -d "{\"content\": \"$S_UPDATE_TITLE\n$MSG\"}" \
                 "$WEBHOOK_URL" > /dev/null
        fi
    fi
done

t_echo "---------------------------------------------------"
t_echo "$S_KLAAR"

if [ -n "$WEBHOOK_URL" ] && [ "$TOTAL_FILES" -gt 0 ]; then
    curl -s -H "Content-Type: application/json" \
         -X POST \
         -d "{\"content\": \"🎬 **SUB-GONE** 🍿\n$S_DISCORD\"}" \
         "$WEBHOOK_URL" > /dev/null
fi
#!/bin/zsh

# Spotify + fzf controller for macOS
# Dependencies: curl, jq, fzf, osascript

setopt pipefail

API="https://api.spotify.com/v1"

die() {
  print -u2 "Error: $*"
  return 1
}

require() {
  command -v "$1" >/dev/null || die "Missing dependency: $1"
}

spotify() {
  osascript -e "tell application \"Spotify\" to $1" 2>/dev/null
}

play_uri() {
  local uri="$1"
  osascript <<EOF
tell application "Spotify"
  activate
  open location "$uri"
end tell
EOF
}

get_token() {
  [[ -n "$SPOTIFY_CLIENT_ID" && -n "$SPOTIFY_CLIENT_SECRET" ]] ||
    die "Set SPOTIFY_CLIENT_ID and SPOTIFY_CLIENT_SECRET in ~/.zshrc"

  curl -fsS -u "$SPOTIFY_CLIENT_ID:$SPOTIFY_CLIENT_SECRET" \
    -d grant_type=client_credentials \
    https://accounts.spotify.com/api/token |
    jq -er '.access_token'
}

search() {
  local query="$1"
  local types="${2:-track,album,artist,playlist}"
  local token

  token=$(get_token) || return 1

  curl -fsSG "$API/search" \
    -H "Authorization: Bearer $token" \
    --data-urlencode "q=$query" \
    --data-urlencode "type=$types" \
    --data-urlencode "limit=30" |
  jq -r '
    def emit($type; $items):
      $items[] |
      [
        .uri,
        (.name // "Unknown"),
        (
          if $type == "track" then
            (([.artists[].name] | join(", ")) + " · " + (.album.name // ""))
          elif $type == "album" then
            ([.artists[].name] | join(", "))
          elif $type == "artist" then
            "Artist"
          else
            ((.owner.display_name // "Playlist") + " · " + ((.tracks.total // 0 | tostring) + " tracks"))
          end
        ),
        $type
      ] | @tsv;

    emit("track"; .tracks.items // []) ,
    emit("album"; .albums.items // []) ,
    emit("artist"; .artists.items // []) ,
    emit("playlist"; .playlists.items // [])
  '
}

menu() {
  local query="${*:-}"

  if [[ -z "$query" ]]; then
    printf "Search Spotify: "
    read -r query
  fi

  [[ -n "$query" ]] || return 0

  local selection
  selection=$(
    search "$query" |
    fzf \
      --ansi \
      --delimiter=$'\t' \
      --with-nth=2.. \
      --prompt="Spotify ❯ " \
      --header="ENTER play/open · CTRL-O open in browser · ESC quit" \
      --preview-window=hidden \
      --bind='ctrl-o:execute-silent(open "https://open.spotify.com/"$(echo {1} | cut -d: -f2-) )'
  )

  [[ -n "$selection" ]] || return 0

  local uri type
  uri=$(printf '%s' "$selection" | cut -f1)
  type=$(printf '%s' "$selection" | cut -f4)

  case "$type" in
    track|album|playlist)
      play_uri "$uri"
      ;;
    artist)
      open "https://open.spotify.com/artist/${uri##*:}"
      ;;
    *)
      die "Unknown Spotify item type: $type"
      ;;
  esac
}

current() {
  osascript <<'EOF'
tell application "Spotify"
  if player state is playing or player state is paused then
    set t to current track
    return name of t & " — " & artist of t & " [" & player state & "]"
  else
    return "Nothing playing"
  end if
end tell
EOF
}

volume() {
  local amount="$1"
  [[ "$amount" == <-> ]] || die "Volume must be 0-100"
  (( amount >= 0 && amount <= 100 )) || die "Volume must be 0-100"
  spotify "set sound volume to $amount"
}

case "${1:-menu}" in
  play|search|menu)
    shift 2>/dev/null
    menu "$@"
    ;;
  pause|toggle)
    spotify "playpause"
    ;;
  next)
    spotify "next track"
    ;;
  prev|previous)
    spotify "previous track"
    ;;
  stop)
    spotify "pause"
    ;;
  resume)
    spotify "play"
    ;;
  current|info)
    current
    ;;
  volume)
    volume "$2"
    ;;
  up)
    spotify "set sound volume to (sound volume + 10)"
    ;;
  down)
    spotify "set sound volume to (sound volume - 10)"
    ;;
  shuffle)
    spotify "set shuffling to not shuffling"
    ;;
  repeat)
    spotify "set repeating to not repeating"
    ;;
  open)
    open -a Spotify
    ;;
  help|-h|--help)
    cat <<'EOF'
Spotify fzf controller

  sp                    Interactive search
  sp search QUERY       Search Spotify
  sp play QUERY         Search and play
  sp pause               Toggle playback
  sp next                Next track
  sp prev                Previous track
  sp stop                Pause
  sp resume              Resume
  sp current             Current track
  sp volume 50           Set volume (0-100)
  sp up                  Volume +10
  sp down                Volume -10
  sp shuffle             Toggle shuffle
  sp repeat              Toggle repeat
  sp open                Open Spotify
EOF
    ;;
  *)
    die "Unknown command: $1 (try sp help)"
    ;;
esac


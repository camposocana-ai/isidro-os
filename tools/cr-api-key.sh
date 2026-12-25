#!/bin/zsh
# cr-api-key.sh: a Mac window where Isidro pastes his Clash Royale API key (developer.clashroyale.com). Dec 20 2026,
# Isidro: "give me a ui to paste it in". The key goes straight into ~/.config/clash-api/key (600). It is never printed,
# logged or shown (hidden field); this prints only whether it saved and whether the API took it.
set -u
D=~/.config/clash-api; mkdir -p $D; chmod 700 $D
K=$(osascript -e 'display dialog "Paste your Clash Royale API key (the long eyJ… text from developer.clashroyale.com → My Account → your key):" default answer "" with hidden answer with title "Clash Pilot: API key" buttons {"Cancel", "Save"} default button "Save" with icon note' -e 'text returned of result' 2>/dev/null) || { echo "cancelled: nothing saved"; exit 1; }
K=${K//[[:space:]]/}
if [[ $K != eyJ* || ${#K} -lt 100 ]]; then
  osascript -e 'display dialog "That doesn'\''t look like a Clash Royale key (it starts with eyJ and is very long). Nothing was saved." buttons {"OK"} with title "Clash Pilot: API key" with icon caution' >/dev/null 2>&1
  echo "not a key: nothing saved"; exit 1
fi
umask 077; print -rn -- "$K" > $D/key; chmod 600 $D/key; unset K
echo "saved to ~/.config/clash-api/key"
if python3 -I ~/Desktop/cr-eye/tools/cr-api.py --cards >/tmp/cr-api-check.txt 2>&1; then
  msg="Saved. Supercell's API accepted the key: $(tail -1 /tmp/cr-api-check.txt)"
else
  msg="Saved, but the API refused it: $(tail -1 /tmp/cr-api-check.txt)"
fi
echo "$msg"; rm -f /tmp/cr-api-check.txt
osascript -e "display dialog \"$msg\" buttons {\"OK\"} with title \"Clash Pilot: API key\"" >/dev/null 2>&1 &

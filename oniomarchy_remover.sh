#!/usr/bin/env bash
# remove-oniomarchy.sh - undo an Oniomarchy install on Omarchy.
#
#   ./remove-oniomarchy.sh                 preview only, changes nothing
#   ./remove-oniomarchy.sh --apply         do the removal
#     --purge-data        also delete the tools' saved data (projects, databases, loot)
#     --keep PKG[,PKG]    do not uninstall these packages
#     --since DATETIME    override the detected install time (2026-11-01T14:00:00)
#
# Run as your normal user, not with sudo.
set -uo pipefail
shopt -s nullglob

APPLY=0 PURGE=0 SINCE="" KEEP=""
while (( $# )); do
  case $1 in
    --apply) APPLY=1 ;;
    --purge-data) PURGE=1 ;;
    --keep) KEEP+=",${2:?--keep needs a value}"; shift ;;
    --since) SINCE=${2:?--since needs a value}; shift ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
(( EUID != 0 )) || { echo "Run as your normal user; the script calls sudo itself." >&2; exit 1; }
command -v pacman >/dev/null || { echo "pacman not found." >&2; exit 1; }

PACMAN_LOG=${PACMAN_LOG:-/var/log/pacman.log}
PACMAN_CONF=/etc/pacman.conf
STATE=$HOME/.local/state/oniomarchy
SHARE=$HOME/.local/share/oniomarchy
OMARCHY=${OMARCHY_PATH:-/usr/share/omarchy}
STAMP=$(date +%Y%m%d%H%M%S)
BACKUP=$HOME/oniomarchy-removal-backup-$STAMP
FAILED=()

say()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
run() {
  if (( APPLY )); then
    "$@" || { FAILED+=("$*"); printf '    FAILED: %s\n' "$*" >&2; }
  else
    printf '    would run: %s\n' "$*"
  fi
}
rm_user() { local p; for p in "$@"; do [[ -e $p || -L $p ]] && run rm -rf -- "$p"; done; }
rm_root() { local p; for p in "$@"; do [[ -e $p || -L $p ]] && run sudo rm -rf -- "$p"; done; }

# --- when was it installed? ------------------------------------------------
# Only packages that appeared after this moment are removed, so anything you
# already had (openssh, firefox, ...) stays.
if [[ -z $SINCE ]]; then
  SINCE=$( {
    for f in "$STATE"/install-*.log; do
      basename "$f" | sed -nE 's/^install-(....)(..)(..)-(..)(..)(..)\.log$/\1-\2-\3T\4:\5:\6/p'
    done
    sed -nE 's/^\[([0-9T:-]{19})[^]]*\] \[ALPM\] installed oniomarchy-keyring .*/\1/p' "$PACMAN_LOG" 2>/dev/null
  } | sort | head -n1 )
fi
SINCE=${SINCE/ /T}

PACKAGES=(
  aircrack-ng airgeddon airspy android-apktool-bin apache armitage-git autopsy beef-xss
  bettercap binwalk bully burpsuite caido-cli caido-desktop can-utils cherrytree chirp-next
  cosign cowpatty cubicsdr dirb dump1090-git ettercap exploitdb eyewitness-git
  fern-wifi-cracker-git ffuf firefox foremost freerdp ghidra ghidra-git gnuradio gobuster
  gophish gqrx hackrf hashcat hcxdumptool hcxtools hostapd hydra impacket inspectrum iptables
  jadx java17-openjfx-bin jdk-openjdk jdk17-openjdk john john-git keepassxc kismet
  libvncserver limesuite macchanger maltego masscan mat2 metasploit metasploit-git
  multimon-ng nginx nikto nmap nuclei openbsd-netcat openssh peass-ng perl-image-exiftool
  perl-xml-writer pixiewps postgresql powershell-bin powershell-empire-git
  python-standard-asyncore python-wxpython qspectrumanalyzer radare2 reaver recon-ng
  remmina responder routersploit rtl-sdr rtl_433 seclists sherlock sleuthkit sleuthkit-java
  sliver soapysdr social-engineer-toolkit sqlmap sslscan steghide supersdr testdisk
  theharvester-git tor torsocks urh veracrypt veracrypt-console-bin volatility3 wfuzz wifite
  wireshark-qt wordlists wpscan xorg-xhost
)

# True when the package is installed now and was not installed before $SINCE.
new_since_install() {
  awk -v pkg="$1" -v since="$SINCE" '
    $2 == "[ALPM]" && $4 == pkg {
      t = substr($1, 2, 19)
      if (t < since) before = $3
      else if (first == "") first = $3
    }
    END { exit !(first == "installed" && (before == "" || before == "removed")) }
  ' "$PACMAN_LOG"
}

REMOVE=() KEPT_OLD=()
declare -A SELECTED=()
if [[ -n $SINCE && -r $PACMAN_LOG ]]; then
  installed=$(pacman -Qq)
  for p in "${PACKAGES[@]}"; do
    grep -qxF -- "$p" <<<"$installed" || continue
    [[ ",$KEEP," == *",$p,"* ]] && continue
    if new_since_install "$p"; then SELECTED[$p]=1; else KEPT_OLD+=("$p"); fi
  done
  # Drop anything that a package outside the list still needs.
  changed=1
  while (( changed )); do
    changed=0
    for p in "${!SELECTED[@]}"; do
      users=$(LC_ALL=C pacman -Qi "$p" | sed -n 's/^Required By *: //p')
      for u in $users; do
        [[ $u == None || -n ${SELECTED[$u]:-} ]] && continue
        note "keeping $p: still needed by $u"
        unset "SELECTED[$p]"; changed=1; break
      done
    done
  done
  (( ${#SELECTED[@]} )) && mapfile -t REMOVE < <(printf '%s\n' "${!SELECTED[@]}" | sort)
fi
removing() { [[ -n ${SELECTED[$1]:-} ]]; }

say "Install time detected: ${SINCE:-NOT FOUND}"
[[ -n $SINCE ]] || note "No packages will be removed. Pass --since to set the time."
note "packages to uninstall (${#REMOVE[@]}): ${REMOVE[*]:-none}"
note "listed but older than the install, kept: ${KEPT_OLD[*]:-none}"

if (( APPLY )); then
  read -rp $'\nProceed with removal? [y/N] ' answer
  [[ $answer == [yY] ]] || exit 0
  sudo -v || exit 1
  mkdir -p "$BACKUP"
fi

# --- 1. stop it reinstalling itself ---------------------------------------
say "Removing the post-update hook"
rm_user "$HOME/.config/omarchy/hooks/post-update.d/oniomarchy-update.hook"

# --- 2. bar plugins --------------------------------------------------------
say "Restoring network state and removing bar plugins"
PLUGINS=$HOME/.config/omarchy/plugins
[[ -x $PLUGINS/oniomarchy.godark/godark && -f ${XDG_STATE_HOME:-$HOME/.local/state}/godark/state ]] &&
  run "$PLUGINS/oniomarchy.godark/godark" light
[[ -x $PLUGINS/oniomarchy.macarchy/macarchy ]] && run "$PLUGINS/oniomarchy.macarchy/macarchy" panic
if [[ -x /usr/local/bin/tormarchy ]]; then
  run sudo /usr/local/bin/tormarchy uninstall
  id -nG | tr ' ' '\n' | grep -qx tor && run sudo gpasswd -d "$USER" tor
  rm_root /etc/tormarchy
fi
for id in tripleu.tor oniomarchy.macarchy oniomarchy.godark; do
  [[ -e $PLUGINS/$id ]] && run omarchy plugin remove "$id" --yes
done
rm_user "$HOME/.local/state/godark"

# --- 3. services -----------------------------------------------------------
say "Stopping services"
removing metasploit && command -v msfdb >/dev/null && run msfdb stop
for pair in openssh:sshd postgresql:postgresql apache:httpd nginx:nginx beef-xss:beef tor:tor; do
  removing "${pair%:*}" && run sudo systemctl disable --now "${pair#*:}.service"
done

# --- 4. packages -----------------------------------------------------------
say "Uninstalling packages and their unused dependencies"
if (( ${#REMOVE[@]} )); then
  if (( APPLY )); then
    # pacman shows its full list and asks before removing anything.
    sudo pacman -Rns "${REMOVE[@]}" || {
      echo "Packages were not removed, so the script stops here. Fix the error above" >&2
      echo "(or use --keep) and run it again." >&2
      exit 1
    }
  else
    pacman -Rns --print --print-format '    %n' "${REMOVE[@]}" || note "pacman reported a problem above"
  fi
fi

# --- 5. the [oniomarchy] repository ---------------------------------------
say "Removing the [oniomarchy] package repository and signing key"
pacman -Qq oniomarchy-keyring &>/dev/null && run sudo pacman -R --noconfirm oniomarchy-keyring
if grep -q '^\[oniomarchy\]' "$PACMAN_CONF"; then
  run sudo cp -a "$PACMAN_CONF" "$PACMAN_CONF.bak.$STAMP"
  run sudo sed -i '/^\[oniomarchy\]$/,/^\[/{ /^\[oniomarchy\]$/d; /^\[/!d }' "$PACMAN_CONF"
fi
KEY=0F5F9214F312B067ECBF1DF125E2C00AA6340BD0
pacman-key --list-keys "$KEY" &>/dev/null && run sudo pacman-key --delete "$KEY"
rm_root /var/lib/pacman/sync/oniomarchy.{db,files} /var/lib/pacman/sync/oniomarchy.{db,files}.sig

# --- 6. system files -------------------------------------------------------
say "Removing installed commands and system files"
rm_root /usr/local/bin/oniomarchy /usr/local/bin/oniomarchy-{tool-help,fern-launch,gophish,proxy-trust,revshell,http-server,serve-linpeas,serve-winpeas} \
  /usr/local/bin/service-action /usr/local/bin/service-confirm-action /usr/local/bin/hexstrike-server \
  /usr/local/lib/oniomarchy /usr/local/share/oniomarchy
for w in /usr/local/bin/recon-ng /usr/local/bin/theHarvester; do
  grep -q 'share/oniomarchy' "$w" 2>/dev/null && rm_root "$w"
done
if [[ -f /etc/systemd/system/beef.service ]]; then
  rm_root /etc/systemd/system/beef.service
  run sudo systemctl daemon-reload
fi
POLICY=/etc/firefox/policies/policies.json
if grep -q 'oniomarchy' "$POLICY" 2>/dev/null; then
  (( APPLY )) && cp "$POLICY" "$BACKUP/firefox-policies.json"
  rm_root "$POLICY"
fi
anchors=(/etc/ca-certificates/trust-source/anchors/oniomarchy-proxy-*.crt)
if (( ${#anchors[@]} )); then
  rm_root "${anchors[@]}"
  run sudo update-ca-trust
fi

# --- 7. menu ---------------------------------------------------------------
say "Removing menu entries"
MENU=$HOME/.config/omarchy/extensions/omarchy-menu.jsonc
if grep -q '// BEGIN oniomarchy' "$MENU" 2>/dev/null; then
  if (( APPLY )); then
    cp "$MENU" "$BACKUP/omarchy-menu.jsonc"
    tmp=$(mktemp)
    # Delete a block only when both of its markers exist.
    awk '
      { l[NR] = $0 }
      END {
        for (i = 1; i <= NR; i++) {
          if (l[i] ~ /\/\/ BEGIN oniomarchy [a-z]+ menu/) {
            split(l[i], a, "BEGIN oniomarchy "); split(a[2], b, " ")
            for (j = i + 1; j <= NR; j++) if (index(l[j], "// END oniomarchy " b[1] " menu")) break
            if (j <= NR) { i = j; continue }
          }
          print l[i]
        }
      }' "$MENU" > "$tmp" && cat "$tmp" > "$MENU" || FAILED+=("edit $MENU")
    rm -f "$tmp"
  else
    note "would delete the 'BEGIN/END oniomarchy' blocks from $MENU (your own entries stay)"
  fi
fi

# --- 8. web apps -----------------------------------------------------------
say "Removing web apps"
while IFS='|' read -r name url; do
  f="$HOME/.local/share/applications/$name.desktop"
  grep -qF -- "$url" "$f" 2>/dev/null || continue
  # A launcher older than the install is one you made yourself.
  if [[ -n $SINCE && $(date -r "$f" +%Y-%m-%dT%H:%M:%S) < $SINCE ]]; then
    note "keeping $name (older than the install)"; continue
  fi
  run env OMARCHY_REMOVE_NOTIFY=false omarchy webapp remove "$name"
done <<'APPS'
revshells.com|https://www.revshells.com/
Shodan|https://www.shodan.io/
Exploit-DB|https://www.exploit-db.com/
ATT&CK Navigator|https://mitre-attack.github.io/attack-navigator/
GTFOBins|https://gtfobins.org/
LOLBAS|https://lolbas-project.github.io/
Censys|https://search.censys.io/
VirusTotal|https://www.virustotal.com/gui/home/upload
Have I Been Pwned|https://haveibeenpwned.com/
PimEyes|https://pimeyes.com/en
SSL Labs|https://www.ssllabs.com/ssltest/
urlscan.io|https://urlscan.io/
WiGLE|https://wigle.net/
any.run|https://any.run/
OSINT Framework|https://osintframework.com/
CyberChef|https://cyberchef.org/
KiwiSDR Public Receivers|http://kiwisdr.com/public/
SIGIDWiki|https://www.sigidwiki.com/
APPS

# --- 9. branding and wallpapers -------------------------------------------
say "Restoring Omarchy branding and wallpapers"
for pair in about:icon.txt screensaver:logo.txt; do
  slot=${pair%:*}
  cur=$HOME/.config/omarchy/branding/$slot.txt
  if [[ -f $cur ]] && cmp -s "$cur" "$SHARE/branding/$slot.txt"; then
    run cp "$OMARCHY/${pair#*:}" "$cur"
  elif [[ -f $cur ]]; then
    note "$slot art left alone; if it still shows the Oniomarchy mask: omarchy branding $slot reset"
  fi
done
BG_LINK=$HOME/.local/state/omarchy/current/background
current_bg=$(readlink "$BG_LINK" 2>/dev/null || true)
walls=("$HOME"/.config/omarchy/backgrounds/*/oniomarchy-*.png)
(( ${#walls[@]} )) && rm_user "${walls[@]}"
[[ $current_bg == */oniomarchy-* ]] && run omarchy theme bg next

# --- 10. leftovers in your home directory ---------------------------------
say "Removing Oniomarchy's own folders"
if (( ! PURGE )) && [[ -d $SHARE/gophish && -f $SHARE/gophish/config.json ]]; then
  run mv "$SHARE/gophish" "$HOME/gophish-data-$STAMP"
fi
rm_user "$SHARE" "$STATE" "$HOME/.config/oniomarchy"

if (( PURGE )); then
  say "Deleting tool data"
  data() { local pkg=$1; shift; removing "$pkg" && rm_user "$@"; }
  data metasploit "$HOME/.msf4"
  data metasploit-git "$HOME/.msf4"
  data maltego "$HOME/.maltego"
  data burpsuite "$HOME/.BurpSuite"
  data ghidra "$HOME/.ghidra" "$HOME/.config/ghidra"
  data sqlmap "$HOME/.sqlmap" "$HOME/.local/share/sqlmap"
  data recon-ng "$HOME/.recon-ng"
  data nuclei "$HOME/nuclei-templates" "$HOME/.config/nuclei"
  data hashcat "$HOME/.hashcat" "$HOME/.local/share/hashcat"
  data john "$HOME/.john"
  data wpscan "$HOME/.wpscan"
  data social-engineer-toolkit "$HOME/.set"
  data cherrytree "$HOME/.config/cherrytree"
  data wireshark-qt "$HOME/.config/wireshark"
  removing postgresql && rm_root /var/lib/postgres/data
fi

# --- done ------------------------------------------------------------------
if (( ! APPLY )); then
  say "Preview only. Nothing was changed. Run again with --apply."
  exit 0
fi
omarchy restart shell &>/dev/null || true
if (( ${#FAILED[@]} )); then
  say "Finished with ${#FAILED[@]} failed step(s):"
  printf '    %s\n' "${FAILED[@]}"
  exit 1
fi
say "Done. Backups are in $BACKUP. Reboot, then run: omarchy update"

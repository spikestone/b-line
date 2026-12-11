#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 nxtlvltech. B-Line, built on Niluthon's Xenithium; Apache-2.0 (see LICENSE, NOTICE).
#
# bline-manage.sh - manage B-Line from the terminal. A menu with the live state and the card in the header, a
# dashboard, start/stop/restart, logs, the handover, the tuning, the card sensors. Every action is one of the
# existing scripts (bline-ctl.sh, bline-switch.sh); nothing is duplicated here.
#
#   scripts/bline-manage.sh                     the menu (default)
#   scripts/bline-manage.sh dashboard           the live view only (loop; Ctrl-C exits)
#   scripts/bline-manage.sh start|stop|restart|status|logs [NAME]|models
#   scripts/bline-manage.sh switch to-bline|to-llama|status
#   scripts/bline-manage.sh gpu                 the card: sensors, memory, power
#   scripts/bline-manage.sh tuning              show copies.env, offer to edit it
set -euo pipefail
BLINE_HOME=$(realpath -m "${BLINE_HOME:-$HOME/.local/share/bline}")
REPO=$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd)
CTL=$REPO/scripts/bline-ctl.sh
SWITCH=$REPO/scripts/bline-switch.sh
RUN=$BLINE_HOME/run
LOGS=$BLINE_HOME/logs
LAYOUT=$BLINE_HOME/layout
REFRESH=${BLINE_MANAGE_REFRESH:-3}          # seconds between dashboard updates
if [ -t 1 ]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; D=$'\e[2m'; Z=$'\e[0m'
else B= G= Y= R= D= Z=; fi
[ -f "$LAYOUT" ] || { echo "bline-manage: no $LAYOUT: run scripts/install.sh first" >&2; exit 1; }

# ---- the layout (key=value lines; the last wins) -----------------------------------------------------------------------
layout_get() { sed -n "s/^$1=//p" "$LAYOUT" | tail -1; }
REPO_L=$(layout_get repo)
if [ -n "$REPO_L" ]; then REPO=$REPO_L; CTL=$REPO/scripts/bline-ctl.sh; SWITCH=$REPO/scripts/bline-switch.sh; fi
UI_PORT_L=$(layout_get ui_port)
HOST_L=$(layout_get copy_host); [ -n "$HOST_L" ] || HOST_L=$(layout_get host) || HOST_L=127.0.0.1
reach() { case $1 in 0.0.0.0|localhost|"") echo 127.0.0.1 ;; *) echo "$1" ;; esac; }

# ---- state -------------------------------------------------------------------------------------------------------------
alive() { # pidfile name : the pid in the file is alive and carries our tag
  local f=$RUN/$1.pid p tag
  [ -f "$f" ] || return 1
  p=$(cat "$f" 2>/dev/null) || return 1
  [ -n "$p" ] || return 1
  kill -0 "$p" 2>/dev/null || return 1
  tag=$(tr '\0' '\n' < "/proc/$p/environ" 2>/dev/null | sed -n 's/^BLINE_TAG=//p')
  [ "${tag:-}" = "$BLINE_HOME:$1" ]
}
health() { curl -fsS -m 3 -o /dev/null "http://$2:$1/health" 2>/dev/null; }
state_of() { # name port -> healthy | up | down
  local name=$1 port=$2
  if alive "$name"; then health "$port" "$(reach "$HOST_L")" && { echo healthy; return; }; echo up; else echo down; fi
}
paint() { # state -> colored; healthy green, up yellow, down red
  case $1 in
    healthy) printf '%s%s%s' "$G" "$1" "$Z" ;;
    up)      printf '%s%s%s' "$Y" "$1" "$Z" ;;
    down)    printf '%s%s%s' "$R" "$1" "$Z" ;;
    *)       printf '%s' "$1" ;;
  esac
}

# ---- the card: temperature, power, memory (xe hwmon; reading needs no root) --------------------------------------------
# The xe driver numbers its sensors from temp2 (temp1 is absent) and names the power file "power" (not
# power1_average), and it may leave the power file empty. So: detect a hwmon dir by any temp*_input, and read
# power from whichever file actually carries a value.
hwmon_dir() {
  local d h f
  for d in /sys/class/drm/card*/device; do
    for h in "$d"/hwmon/*; do
      [ -d "$h" ] || continue
      for f in "$h"/temp*_input; do [ -e "$f" ] && { printf '%s' "$h"; return 0; }; done
    done
  done
  return 1
}
card_sensors() { # -> lines "label value" (millidegrees / microwatts, as the driver reports them)
  local hwmon=$1 f n v l p
  for f in "$hwmon"/temp*_input; do
    [ -e "$f" ] || continue
    v=$(cat "$f" 2>/dev/null) || continue
    [ -n "$v" ] || continue
    n=${f##*/}; n=${n%_input}
    l=$(cat "$hwmon/${n}_label" 2>/dev/null) || l=$n
    printf '%s %s\n' "$l" "$v"
  done
  # power: the instantaneous draw is "power" on some drivers, "power1_average" on others; it may be empty
  for p in "$hwmon"/power "$hwmon"/power1_average; do
    [ -e "$p" ] || continue
    v=$(cat "$p" 2>/dev/null) || continue
    [ -n "$v" ] && { printf 'power %s\n' "$v"; return 0; }
  done
  return 0
}
card_mem() { # -> "used total" (bytes) from the card's memory info, or nothing
  local f used total
  f=$(ls /sys/class/drm/card*/device/mem_info* 2>/dev/null | head -1)
  [ -n "$f" ] || return 1
  used=$(sed -n 's/^vram_used://p' "$f" 2>/dev/null) || true
  total=$(sed -n 's/^vram_total://p' "$f" 2>/dev/null) || true
  [ -n "$used" ] && [ -n "$total" ] && { printf '%s %s\n' "$used" "$total"; return 0; }
  return 1
}
gib() { awk "BEGIN{printf \"%.1f\", $1/1073741824}"; }
gpu_line() { # one compact line for the header: the sensors that matter (pkg, vram, power, memory)
  local hwmon out="" m
  hwmon=$(hwmon_dir) || { printf '%s' "(card sensors: none)"; return 0; }
  while read -r l v; do
    case $l in
      pkg)   out="${out}pkg $(awk "BEGIN{printf \"%.0f\", $v/1000}")C  " ;;
      vram)  out="${out}vram $(awk "BEGIN{printf \"%.0f\", $v/1000}")C  " ;;
      power) out="${out}$(awk "BEGIN{printf \"%.0f\", $v/1000000}")W  " ;;
    esac
  done < <(card_sensors "$hwmon")
  if m=$(card_mem); then
    out="${out}mem $(gib "$(echo "$m" | awk '{print $1}')")/$(gib "$(echo "$m" | awk '{print $2}')") GiB"
  fi
  printf '%s' "${out:-(no sensors)}"
}

# ---- the header box: what runs, what the card does ----------------------------------------------------------------------
# The layout's copy line is "copy <name> <cards> <port> <render nodes>" and the router line is "router <port>"
# (same parsing as bline-ctl.sh, which strips the leading keyword).
header() {
  local sup="down" kw name cards port st rport
  alive supervisor && sup="up"
  printf '%ssupervisor %s%s' "$D" "$(paint "$sup")" "$Z"
  while read -r kw name cards port _; do
    st=$(state_of "$name" "$port")
    printf '  %s %s' "$name" "$(paint "$st")"
  done < <(grep '^copy ' "$LAYOUT" 2>/dev/null)
  rport=$(sed -n 's/^router //p' "$LAYOUT" 2>/dev/null | tail -1)
  if [ -n "$rport" ]; then
    st=$(state_of router "$rport")
    printf '  router %s' "$(paint "$st")"
  fi
  if [ -n "$UI_PORT_L" ]; then
    st=$(state_of ui "$UI_PORT_L")
    printf '  ui %s' "$(paint "$st")"
  fi
  printf '\n'
  printf '%scard  %s%s\n' "$D" "$(gpu_line)" "$Z"
}

# ---- the dashboard: one screen, refreshed in place ----------------------------------------------------------------------
dashboard() {
  trap 'printf "\n"; exit 0' INT TERM
  while :; do
    {
      printf '\e[H\e[2J'
      printf '%sB-Line%s  dashboard  (%ss refresh; Ctrl-C exits)\n' "$B" "$Z" "$REFRESH"
      header
      printf '\n%s-- recent logs --%s\n' "$D" "$Z"
      local l
      for l in supervisor copy1 ui; do
        [ -f "$LOGS/$l.log" ] && tail -n 2 "$LOGS/$l.log" 2>/dev/null | sed "s/^/  $l: /"
      done
      printf '%s\n' "  (menu: scripts/bline-manage.sh)"
    } > /dev/tty 2>/dev/null || true
    sleep "$REFRESH"
  done
}

# ---- the actions: one line each, they are the existing scripts -------------------------------------------------------------
act_start()   { "$CTL" start; }
act_stop()    { "$CTL" stop; }
act_restart() { "$CTL" restart; }
act_status()  { "$CTL" status; }
act_models()  { "$CTL" models; }
act_logs()    { ( "$CTL" logs "${1:-copy1}" ); }
act_switch_to()   { "$SWITCH" to-bline; }
act_switch_back() { "$SWITCH" to-llama; }
act_gpu() { # the card right now, in full
  local hwmon m
  hwmon=$(hwmon_dir) || { echo "bline-manage: no card sensors found"; return 1; }
  echo "card sensors ($hwmon):"
  card_sensors "$hwmon" | while read -r l v; do
    case $l in
      *pkg*|*vram*|*mctrl*|*pcie*) printf '  %-14s %s C\n' "$l" "$(awk "BEGIN{printf \"%.0f\", $v/1000}")" ;;
      power)    printf '  %-14s %s W\n' "$l" "$(awk "BEGIN{printf \"%.1f\", $v/1000000}")" ;;
      *)        printf '  %-14s %s\n' "$l" "$v" ;;
    esac
  done
  if m=$(card_mem); then printf '  %-14s %s / %s GiB\n' memory "$(gib "$(echo "$m" | awk '{print $1}')")" "$(gib "$(echo "$m" | awk '{print $2}')")"; fi
}
act_tuning() { # the tuning file: show it, offer to edit it (then restart to apply)
  local f=$BLINE_HOME/copies.env a
  echo "== $f =="
  cat "$f" 2>/dev/null || { echo "(missing: run scripts/bline-restore-tuning.sh)"; return 0; }
  echo
  if [ -t 0 ] && [ -t 1 ]; then
    printf 'open in $EDITOR? [y/N] '
    read -r a </dev/tty || a=n
    case $a in
      y|Y) "${EDITOR:-nano}" "$f" && echo "saved. Apply with: scripts/bline-ctl.sh restart" ;;
      *) echo "(left as is)" ;;
    esac
  else
    echo "(not a terminal: edit $f yourself, then scripts/bline-ctl.sh restart)"
  fi
}
# ---- the menu ---------------------------------------------------------------------------------------------
menu() {
  local choice rows cols
  rows=$(tput lines 2>/dev/null || echo 24)
  cols=$(tput cols 2>/dev/null || echo 80)
  while :; do
    printf '\e[H\e[2J'
    printf '%sB-Line%s  manage  (%sx%s)\n' "$B" "$Z" "$cols" "$rows"
    header
    printf '\n'
    if [ "$rows" -ge 14 ]; then
      choice=$(whiptail --title "B-Line" --menu "Choose an action (Esc/q quits):" 12 58 8 \
        "1" "Dashboard (live view)" \
        "2" "Start (supervisor + copies)" \
        "3" "Stop (graceful; the KV spill is flushed)" \
        "4" "Restart (after a tuning change)" \
        "5" "Logs (supervisor / copy1 / ui)" \
        "6" "Card (sensors, memory, power)" \
        "7" "Tuning (copies.env: edit, then restart)" \
        "8" "Handover (to B-Line / back to llama-server)" \
        3>&1 1>&2 2>&3) || { printf '%s\n' "bline-manage: bye"; return 0; }
    else
      # tiny terminal: a plain numbered menu instead of whiptail
      printf '%s1%s Dashboard   %s2%s Start     %s3%s Stop\n' "$B" "$Z" "$B" "$Z" "$B" "$Z"
      printf '%s4%s Restart   %s5%s Logs      %s6%s Card\n' "$B" "$Z" "$B" "$Z" "$B" "$Z"
      printf '%s7%s Tuning    %s8%s Handover  %sq%s Quit\n' "$B" "$Z" "$B" "$Z" "$B" "$Z"
      printf '\nchoice: '
      read -r choice </dev/tty || { printf '%s\n' "bline-manage: bye"; return 0; }
    fi
    case $choice in
      1) dashboard ;;
      2) act_start;   printf '\n%s\n' "Press Enter ..."; read -r </dev/tty || true ;;
      3) act_stop;    printf '\n%s\n' "Press Enter ..."; read -r </dev/tty || true ;;
      4) act_restart; printf '\n%s\n' "Press Enter ..."; read -r </dev/tty || true ;;
      5) local n
         if [ "$rows" -ge 12 ]; then
           n=$(whiptail --title "Logs" --menu "Follow which log? (Ctrl-C stops)" 10 40 4 \
             "supervisor" "the supervisor loop" "copy1" "the server" "ui" "the web dashboard" \
             3>&1 1>&2 2>&3) || continue
         else
           printf 'supervisor / copy1 / ui: '; read -r n </dev/tty || continue
         fi
         act_logs "$n" ;;
      6) act_gpu; printf '\n%s\n' "Press Enter ..."; read -r </dev/tty || true ;;
      7) act_tuning; printf '\n%s\n' "Press Enter ..."; read -r </dev/tty || true ;;
      8) local s
         if [ "$rows" -ge 12 ]; then
           s=$(whiptail --title "Handover" --menu "What should happen?" 10 50 3 \
             "to-bline" "hand the card to B-Line (runs install.sh)" "to-llama" "give the card back: stop B-Line" \
             3>&1 1>&2 2>&3) || continue
         else
           printf 'to-bline / to-llama: '; read -r s </dev/tty || continue
         fi
         if [ "$s" = to-bline ]; then act_switch_to; else act_switch_back; fi
         printf '\n%s\n' "Press Enter ..."; read -r </dev/tty || true ;;
      *) : ;;
    esac
  done
}

# ---- dispatch ----------------------------------------------------------------------------------------------------------
case ${1:-menu} in
  menu)      menu ;;
  dashboard) dashboard ;;
  start|stop|restart|status|models) shift 2>/dev/null || true; "$CTL" "$@" ;;
  logs)      shift; act_logs "${1:-copy1}" ;;
  switch)    shift; case ${1:-} in to-bline|to-llama|status) "$SWITCH" "$@" ;; *) echo "usage: bline-manage.sh switch to-bline|to-llama|status" >&2; exit 2 ;; esac ;;
  gpu)       act_gpu ;;
  tuning)    act_tuning ;;
  -h|--help|help) sed -n '3,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' ;;
  *) echo "usage: bline-manage.sh [menu|dashboard|start|stop|restart|status|logs [NAME]|models|switch to-bline|to-llama|status|gpu|tuning]" >&2; exit 2 ;;
esac
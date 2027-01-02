#!/usr/bin/env bash
# Patchwork Labs Google Workspace setup (GAM7)
#
# Adds and verifies the secondary domains, which stay manual. OUs, groups,
# group settings and role memberships are in terraform/workspace. User
# accounts and attributes come from Microsoft Entra provisioning. See
# ad/README.md.
#
# Usage:
#   ./patchwork-workspace-setup.sh domains     add secondary domains, print verification records
#   ./patchwork-workspace-setup.sh verify      verify domains after DNS records are in
#
# Not using set -e on purpose: GAM exits nonzero on "already exists",
# and reruns should just skip what's there.
set -u

GAM="${GAM_BIN:-$HOME/bin/gam7/gam} select patchwork"
SECONDARY=(hackboston.dev hackathon.help)

phase_domains() {
  for d in "${SECONDARY[@]}"
  do
    $GAM create domain "$d"
    $GAM create verify "$d"
  done
  echo
  echo "Add the TXT records above at your DNS provider, wait a few minutes, then run: $0 verify"
}

phase_verify() {
  for d in "${SECONDARY[@]}"
  do
    $GAM update verify "$d" txt
  done
  $GAM print domains
}

case "${1:-}" in
  domains) phase_domains ;;
  verify)  phase_verify ;;
  *) echo "usage: $0 domains|verify" ; exit 1 ;;
esac

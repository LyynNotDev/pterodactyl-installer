#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Project 'pterodactyl-installer'                                                    #
#                                                                                    #
# Copyright (C) 2018 - 2026, Vilhelm Prytz, <vilhelm@prytznet.se>                    #
#                                                                                    #
#   This program is free software: you can redistribute it and/or modify             #
#   it under the terms of the GNU General Public License as published by             #
#   the Free Software Foundation, either version 3 of the License, or                #
#   (at your option) any later version.                                              #
#                                                                                    #
#   This program is distributed in the hope that it will be useful,                  #
#   but WITHOUT ANY WARRANTY; without even the implied warranty of                   #
#   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the                    #
#   GNU General Public License for more details.                                     #
#                                                                                    #
#   You should have received a copy of the GNU General Public License                #
#   along with this program.  If not, see <https://www.gnu.org/licenses/>.           #
#                                                                                    #
# https://github.com/pterodactyl-installer/pterodactyl-installer/blob/master/LICENSE #
#                                                                                    #
# This script is not associated with the official Pterodactyl Project.               #
# https://github.com/pterodactyl-installer/pterodactyl-installer                     #
#                                                                                    #
######################################################################################

export GITHUB_SOURCE="master"
export SCRIPT_RELEASE="lyyncode-1.0"
export GITHUB_BASE_URL="https://raw.githubusercontent.com/LyynNotDev/pterodactyl-installer"

LOG_PATH="/var/log/pterodactyl-installer.log"

# check for curl
if ! [ -x "$(command -v curl)" ]; then
  echo "* curl is required in order for this script to work."
  echo "* install using apt (Debian and derivatives) or yum/dnf (CentOS)"
  exit 1
fi

# Always remove lib.sh, before downloading it
[ -f /tmp/lib.sh ] && rm -rf /tmp/lib.sh
curl -fsSL -o /tmp/lib.sh "$GITHUB_BASE_URL"/master/lib/lib.sh
# shellcheck source=lib/lib.sh
source /tmp/lib.sh

execute() {
  if [[ -n $2 ]]; then
    INSTALL_SETTINGS=$(mktemp)
    export INSTALL_SETTINGS
    trap 'rm -f "$INSTALL_SETTINGS"' EXIT
  fi
  echo -e "\n\n* pterodactyl-installer $(date) \n\n" >>$LOG_PATH

  [[ "$1" == *"canary"* ]] && export GITHUB_SOURCE="master" && export SCRIPT_RELEASE="canary"
  update_lib_source
  run_ui "${1//_canary/}" |& tee -a $LOG_PATH

  if [[ -n $2 ]]; then
    echo -e -n "* Installation of $1 completed. Do you want to proceed to $2 installation? (y/N): "
    read -r CONFIRM
    if is_yes "$CONFIRM"; then
      execute "$2"
    else
      error "Installation of $2 aborted."
      exit 1
    fi
  fi
}

welcome ""

done=false
while [ "$done" == false ]; do
  options=(
    $'Install panel + Wings (auto node, auto-green, auto resource detection)\n'
    $'Install panel only\n'
    $'Install Wings only (auto node, auto-green, auto resource detection)\n'
    $'Fix daemon port 8080 restricted by provider firewall (route via nginx 443)\n'
    $'Uninstall panel + Wings (fully clean: services, files, database)\n'
  )

  actions=(
    "panel;wings"
    "panel"
    "wings"
    "fix-port"
    "uninstall"
  )

  output "What would you like to do?"

  for i in "${!options[@]}"; do
    output "[$i] ${options[$i]}"
  done

  echo -n "* Input 0-$((${#actions[@]} - 1)): "
  read -r action

  [ -z "$action" ] && error "Input is required" && continue

  if [[ ! "$action" =~ ^[0-9]$ ]] || (( action >= ${#actions[@]} )); then
    error "Invalid option"
    continue
  fi
  done=true

  if [ "${actions[$action]}" == "fix-port" ]; then
    update_lib_source
    run_ui "fix-port" |& tee -a $LOG_PATH
    continue
  fi

  if [ "${actions[$action]}" == "uninstall" ]; then
    update_lib_source
    run_ui "uninstall" |& tee -a $LOG_PATH
    continue
  fi

  IFS=";" read -r i1 i2 <<<"${actions[$action]}"
  execute "$i1" "$i2"

  # wings-only and panel+wings get auto node provisioning; panel-only skips it
  if [ "$i1" == "panel" ] && [ -z "$i2" ]; then
    success "Panel-only installation completed."
    continue
  fi

  # auto node provisioning: resource detection, node creation, auto-green,
  # external daemon port check (and optional 443 routing fix)
  output ""
  output "* Auto node provisioning started..."
  [ -f /tmp/lib.sh ] && source /tmp/lib.sh
  curl -fsSL -o /tmp/auto-node.sh "$GITHUB_BASE_URL/$GITHUB_SOURCE/lib/auto-node.sh" \
    || { error "Could not fetch auto-node script"; exit 1; }
  # shellcheck source=lib/auto-node.sh
  source /tmp/auto-node.sh

  required_input FQDN_NODE "FQDN for the node daemon (e.g. nodes.example.com): " "FQDN cannot be empty"
  auto_node_resource_report
  auto_node_create
  auto_node_wings_config
  auto_node_port_check
done

# Remove lib.sh, so next time the script is run the, newest version is downloaded.
rm -rf /tmp/lib.sh

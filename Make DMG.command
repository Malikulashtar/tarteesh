#!/bin/bash
# Builds Tarteesh on this Mac and makes Tarteesh.dmg in this folder. Installs nothing.
cd "$(dirname "$0")"
bash "Install Tarteesh.command" --dmg-only

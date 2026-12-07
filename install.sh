#!/bin/bash
# Installs Mac Wi-Fi Signer.app into /Applications.
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

echo "▸ Installation dans /Applications…"
rm -rf "/Applications/Mac Wi-Fi Signer.app"
cp -R "dist/Mac Wi-Fi Signer.app" "/Applications/Mac Wi-Fi Signer.app"

echo "✓ Installé. Ouvrez-le depuis le Launchpad ou :"
echo "  open \"/Applications/Mac Wi-Fi Signer.app\""

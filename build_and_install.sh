#!/bin/zsh
# Compila e instala os dois apps sem abrir o Xcode.
#   ./build_and_install.sh            → Mac + iPhone
#   ./build_and_install.sh mac        → só o app do Mac
#   ./build_and_install.sh iphone     → só o app do iPhone
# Variáveis opcionais: MAC_DEST (padrão /Applications), TEAM_ID, DEVICE (UDID ou nome do iPhone)
set -euo pipefail
cd "$(dirname "$0")"

WHAT="${1:-all}"
MAC_DEST="${MAC_DEST:-/Applications}"
TEAM_ID="${TEAM_ID:-M5RC28CT9U}"
BUILD_DIR="$PWD/build"

if command -v xcodegen >/dev/null 2>&1; then
  echo "▸ Gerando projeto (XcodeGen)…"
  xcodegen generate -q
elif [[ ! -d Bolinha.xcodeproj ]]; then
  echo "✗ Bolinha.xcodeproj não existe e o XcodeGen não está instalado (brew install xcodegen)." >&2
  exit 1
fi

build_mac() {
  echo "▸ Compilando o app do Mac…"
  xcodebuild -project Bolinha.xcodeproj -scheme BolinhaAnalisador -configuration Release -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath "$BUILD_DIR" build -quiet
  local app="$BUILD_DIR/Build/Products/Release/BolinhaAnalisador.app"
  pkill -x BolinhaAnalisador 2>/dev/null || true
  mkdir -p "$MAC_DEST"
  rm -rf "$MAC_DEST/BolinhaAnalisador.app"
  cp -R "$app" "$MAC_DEST/"
  echo "✓ Mac: instalado em $MAC_DEST/BolinhaAnalisador.app"
}

build_iphone() {
  echo "▸ Procurando iPhone conectado pelo cabo…"
  local dev="${DEVICE:-}"
  if [[ -z "$dev" ]]; then
    local json; json="$(mktemp)"
    xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1 || true
    dev="$(/usr/bin/python3 - "$json" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for x in d.get("result", {}).get("devices", []):
    hw = x.get("hardwareProperties", {})
    cp = x.get("connectionProperties", {})
    if hw.get("platform") == "iOS" and hw.get("reality", "physical") == "physical" \
       and cp.get("transportType") == "wired":
        print(hw.get("udid") or x.get("identifier")); break
PY
)"
    rm -f "$json"
  fi
  if [[ -z "$dev" ]]; then
    echo "✗ Nenhum iPhone encontrado no cabo USB. Conecte, desbloqueie e toque em \"Confiar\"." >&2
    return 1
  fi
  echo "  iPhone: $dev"

  echo "▸ Compilando o app do iPhone (assinatura automática, time $TEAM_ID)…"
  xcodebuild -project Bolinha.xcodeproj -scheme BolinhaCam -configuration Release \
    -destination "id=$dev" -derivedDataPath "$BUILD_DIR" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    DEVELOPMENT_TEAM="$TEAM_ID" build -quiet
  local app="$BUILD_DIR/Build/Products/Release-iphoneos/BolinhaCam.app"

  echo "▸ Instalando no iPhone…"
  xcrun devicectl device install app --device "$dev" "$app"
  echo "✓ iPhone: app \"Bolinha Câmera\" instalado."
  echo "  Conta gratuita: o app expira em 7 dias — rode este script de novo para renovar."
  echo "  Primeiro uso: Ajustes > Geral > VPN e Gerenciamento de Dispositivos > confiar no desenvolvedor."
}

case "$WHAT" in
  mac) build_mac ;;
  iphone|ios) build_iphone ;;
  all) build_mac; build_iphone ;;
  *) echo "Uso: $0 [all|mac|iphone]" >&2; exit 2 ;;
esac

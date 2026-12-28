#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
# Instala (o re-registra) el runner self-hosted que ejecuta el job de SonarQube.
# Es universal: no contiene el nombre de ninguna organización; todo entra por variables.
# Idempotente: se puede volver a ejecutar (p. ej. al migrar de organización o al actualizar).
#
# Uso (en el host que ve el servidor SonarQube, como root):
#   ORG=<organización> RUNNER_TOKEN=<token de registro> bash install-runner.sh
# Opcionales:
#   LABELS=sonar-appsec        etiquetas del runner (debe coincidir con `runner-label` del pipeline)
#   RUNNER_USER=gh-runner      usuario Linux dedicado (sin sudo); entra al grupo docker
#   RUNNER_NAME=<host>-sonar   nombre del runner en GitHub
#   RUNNER_GROUP=Default       grupo de runners de la organización
#   RUNNER_VERSION=<x.y.z>     por defecto la última publicada (se verifica su SHA-256)
#
# El token de registro (Settings → Actions → Runners → New runner, o
# `gh api -X POST orgs/<ORG>/actions/runners/registration-token`) vale 1 hora y se usa una vez.
# Seguridad: el runner con acceso a Docker equivale a root en el host. Mantenga desmarcado
# "Allow public repositories" en el grupo de runners y no use `pull_request` de forks.
# ═══════════════════════════════════════════════════════════════════════════
set -euo pipefail

: "${ORG:?defina ORG (organización de GitHub)}"
RUNNER_TOKEN="${RUNNER_TOKEN:-}"   # solo hace falta al registrar (1 hora de vida, un solo uso)
LABELS="${LABELS:-sonar-appsec}"
RUNNER_USER="${RUNNER_USER:-gh-runner}"
RUNNER_NAME="${RUNNER_NAME:-$(hostname -s)-sonar}"
RUNNER_GROUP="${RUNNER_GROUP:-Default}"
[ "$(id -u)" -eq 0 ] || { echo "ERROR: ejecute como root"; exit 1; }
for c in curl jq tar sha256sum systemctl; do command -v "$c" >/dev/null || { echo "ERROR: falta $c"; exit 1; }; done

case "$(uname -m)" in x86_64) ARCH=x64 ;; aarch64) ARCH=arm64 ;; *) echo "ERROR: arquitectura no soportada"; exit 1 ;; esac

# Usuario dedicado, sin sudo.
id "$RUNNER_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$RUNNER_USER"
getent group docker >/dev/null && usermod -aG docker "$RUNNER_USER"
HOME_DIR="$(getent passwd "$RUNNER_USER" | cut -d: -f6)"
DIR="$HOME_DIR/actions-runner"

# Versión y verificación de integridad.
if [ -n "${RUNNER_VERSION:-}" ]; then REL="tags/v${RUNNER_VERSION#v}"; else REL="latest"; fi
META="$(curl -fsSL --retry 3 "https://api.github.com/repos/actions/runner/releases/$REL")"
VER="$(echo "$META" | jq -r .tag_name | sed 's/^v//')"
SHA="$(echo "$META" | jq -r .body | grep -oE "<!-- BEGIN SHA linux-$ARCH -->[0-9a-f]{64}" | grep -oE '[0-9a-f]{64}')"
[ -n "$SHA" ] || { echo "ERROR: no se encontró el SHA-256 del runner $VER"; exit 1; }

if [ ! -x "$DIR/run.sh" ] || [ "$(cat "$DIR/.sm_version" 2>/dev/null)" != "$VER" ]; then
    echo "Instalando runner $VER ($ARCH)"
    TMP="$(mktemp -d -p "${TMPDIR:-/var/tmp}")"; trap 'rm -rf "$TMP"' EXIT
    curl -fSL --retry 3 --progress-bar -o "$TMP/r.tgz" "https://github.com/actions/runner/releases/download/v$VER/actions-runner-linux-$ARCH-$VER.tar.gz"
    echo "$SHA  $TMP/r.tgz" | sha256sum -c - >/dev/null || { echo "ERROR: SHA-256 no coincide"; exit 1; }
    if [ -x "$DIR/svc.sh" ] && [ -f "$DIR/.runner" ]; then (cd "$DIR" && ./svc.sh stop && ./svc.sh uninstall) || true; fi
    mkdir -p "$DIR"; tar -xzf "$TMP/r.tgz" -C "$DIR"; echo "$VER" > "$DIR/.sm_version"
    chown -R "$RUNNER_USER":"$RUNNER_USER" "$DIR"
fi

# Dependencias del runtime .NET del runner (libicu, etc.): script oficial incluido en el runner.
if ! ldconfig -p 2>/dev/null | grep -q libicuuc; then
    echo "Instalando dependencias del runner (installdependencies.sh)"
    if ! "$DIR/bin/installdependencies.sh" >/dev/null 2>&1; then
        # Amazon Linux 2023 no lo detecta el script oficial: instalar libicu con el gestor de paquetes.
        if command -v dnf >/dev/null; then dnf install -y libicu >/dev/null 2>&1
        elif command -v apt-get >/dev/null; then apt-get install -y libicu-dev >/dev/null 2>&1
        fi
        ldconfig -p 2>/dev/null | grep -q libicuuc || { echo "ERROR: no se pudo instalar libicu"; exit 1; }
    fi
fi
# Los motores generan sus reportes con Python 3.10+ (reportlab, openpyxl). Se usa un venv propio del
# runner y se antepone al PATH del servicio, así `python3` y `pip` de los scripts apuntan a él.
PYBIN=""
for c in python3.13 python3.12 python3.11 python3.10 python3; do
    if command -v "$c" >/dev/null && "$c" -c 'import sys; sys.exit(sys.version_info < (3,10))' 2>/dev/null; then PYBIN="$(command -v "$c")"; break; fi
done
if [ -z "$PYBIN" ]; then
    echo "Instalando Python 3.12"
    if command -v dnf >/dev/null; then dnf install -y python3.12 python3.12-pip >/dev/null 2>&1
    elif command -v apt-get >/dev/null; then apt-get install -y python3 python3-venv python3-pip >/dev/null 2>&1
    fi
    for c in python3.12 python3; do command -v "$c" >/dev/null && "$c" -c 'import sys; sys.exit(sys.version_info < (3,10))' 2>/dev/null && { PYBIN="$(command -v "$c")"; break; }; done
    [ -n "$PYBIN" ] || { echo "ERROR: no se pudo instalar Python 3.10+"; exit 1; }
fi
[ -x "$HOME_DIR/venv/bin/python3" ] || su - "$RUNNER_USER" -c "'$PYBIN' -m venv '$HOME_DIR/venv'" \
    || { echo "ERROR: no se pudo crear el venv de Python"; exit 1; }
sed -i '/^PATH=/d' "$DIR/.env" 2>/dev/null || true
echo "PATH=$HOME_DIR/venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" >> "$DIR/.env"
# Evita depender de libicu en el host.
grep -q '^DOTNET_SYSTEM_GLOBALIZATION_INVARIANT' "$DIR/.env" 2>/dev/null || echo "DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1" >> "$DIR/.env"
chown "$RUNNER_USER":"$RUNNER_USER" "$DIR/.env"

# Registro en la organización (--replace permite re-registrar con el mismo nombre).
if [ -f "$DIR/.runner" ] && [ "$(jq -r .gitHubUrl "$DIR/.runner" 2>/dev/null)" != "https://github.com/$ORG" ]; then
    (cd "$DIR" && ./svc.sh stop && ./svc.sh uninstall) 2>/dev/null || true
    rm -f "$DIR/.runner" "$DIR/.credentials" "$DIR/.credentials_rsaparams"
fi
if [ ! -f "$DIR/.runner" ]; then
    [ -n "$RUNNER_TOKEN" ] || { echo "ERROR: defina RUNNER_TOKEN (el runner aún no está registrado)"; exit 1; }
    su - "$RUNNER_USER" -c "cd '$DIR' && DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 ./config.sh --unattended --replace --url 'https://github.com/$ORG' \
        --token '$RUNNER_TOKEN' --labels '$LABELS' --name '$RUNNER_NAME' --runnergroup '$RUNNER_GROUP' --no-default-labels" 2>&1 | tail -15
fi

# Servicio systemd.
cd "$DIR"
./svc.sh status >/dev/null 2>&1 || ./svc.sh install "$RUNNER_USER"
# Autorreparación: el servicio generado por svc.sh trae Restart=no; con esto reinicia solo si el proceso cae.
UNIT="$(cat "$DIR/.service" 2>/dev/null || true)"
if [ -n "$UNIT" ]; then
    mkdir -p "/etc/systemd/system/$UNIT.d"
    printf '[Service]\nRestart=always\nRestartSec=10\n' > "/etc/systemd/system/$UNIT.d/restart.conf"
    systemctl daemon-reload
fi
./svc.sh stop >/dev/null 2>&1 || true
./svc.sh start >/dev/null 2>&1 || true   # reinicio: toma el .env
sleep 3
./svc.sh status | head -3
echo "Listo: runner '$RUNNER_NAME' con etiquetas '$LABELS' en https://github.com/$ORG"

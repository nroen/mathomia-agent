#!/bin/bash

# ====================================================
# 🛠️ Mathomia Hardware Agent Installer
# ====================================================

echo "===================================================="
echo " 🛠️  Installerer Mathomia Hardware Agent..."
echo "===================================================="

# Sjekk at skriptet kjøres som root
if [ "$EUID" -ne 0 ]; then
  echo "❌ Vennligst kjør som root (sudo bash get-mathomia.sh)"
  exit 1
fi

# Installer jq og curl hvis det mangler
if ! command -v jq &> /dev/null || ! command -v curl &> /dev/null; then
    echo "📦 Installerer nødvendige pakker (curl, jq)..."
    apt-get update -y && apt-get install -y curl jq
fi

# Opprett mappe til agenten
INSTALL_DIR="/usr/local/bin/mathomia"
mkdir -p "$INSTALL_DIR"

echo "📥 Henter alt-i-ett-agenten fra Cloudflare..."
curl -fsSL "https://agent.mathomia.com/agent/linux" -o "$INSTALL_DIR/agent.sh" \
  || curl -sSL "https://raw.githubusercontent.com/nroen/mathomia-agent/release/agent.sh" -o "$INSTALL_DIR/agent.sh"
chmod +x "$INSTALL_DIR/agent.sh"

# Wrapper som henter nyeste agent fra Cloudflare ved hver kjøring.
# Da rulles nye agenter ut automatisk ved neste cron-kjøring, uten manuell
# oppdatering av maskinene. Faller tilbake på lokal kopi hvis nedlasting feiler.
cat > "$INSTALL_DIR/run.sh" <<'AGENT_RUNNER_EOF'
#!/bin/bash
AGENT_URL="https://agent.mathomia.com/agent/linux"
FALLBACK_URL="https://raw.githubusercontent.com/nroen/mathomia-agent/release/agent.sh"
AGENT_PATH="/usr/local/bin/mathomia/agent.sh"
TMP_PATH="${AGENT_PATH}.new"

# Hindre overlappende kjøringer (to samtidige agenter mot samme Worker).
if command -v flock >/dev/null 2>&1; then
  exec 9>/var/lock/mathomia-agent.lock
  flock -n 9 || exit 0
fi

if ! curl -fsSL --max-time 30 "$AGENT_URL" -o "$TMP_PATH"; then
  curl -fsSL --max-time 30 "$FALLBACK_URL" -o "$TMP_PATH" || true
fi

if [ -s "$TMP_PATH" ] && bash -n "$TMP_PATH" 2>/dev/null; then
  chmod +x "$TMP_PATH"
  mv "$TMP_PATH" "$AGENT_PATH"
else
  rm -f "$TMP_PATH"
fi

exec bash "$AGENT_PATH"
AGENT_RUNNER_EOF
chmod +x "$INSTALL_DIR/run.sh"

echo "⏰ Setter opp cron-jobb (Kjører hver time)..."
CRON_JOB="0 * * * * /usr/local/bin/mathomia/run.sh > /var/log/mathomia-agent.log 2>&1"
{
  crontab -l 2>/dev/null | grep -v -F "$INSTALL_DIR/agent.sh" | grep -v -F "$INSTALL_DIR/run.sh"
  echo "$CRON_JOB"
} | crontab -

echo "🚀 Kjører første maskinvareskanning umiddelbart..."
bash "$INSTALL_DIR/run.sh"

echo "===================================================="
echo " 🎉 Installasjonen er fullført!"
echo " 🕵️‍♂️ Agenten skanner maskinvaren og sender status hver time."
echo " 🔄 Agenten oppdaterer seg selv fra Cloudflare (agent.mathomia.com) ved hver kjøring."
echo "===================================================="

#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Prepara uma VM Ampere (Ubuntu 22.04/24.04, arm64) recém-criada na OCI.
# Roda UMA vez, como o usuário `ubuntu`.
#
#   curl -fsSL <raw-url>/bootstrap-vm.sh | bash
# ---------------------------------------------------------------------------
set -euo pipefail

echo "→ pacotes base"
sudo apt-get update -qq
sudo apt-get install -y -qq ca-certificates curl gnupg

echo "→ Docker Engine + compose plugin"
if ! command -v docker >/dev/null 2>&1; then
  sudo install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  sudo chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
  sudo apt-get update -qq
  sudo apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  sudo usermod -aG docker "$USER"
fi

# A imagem Ubuntu da OCI vem com iptables fechado ALÉM da Security List da VCN.
# Abrir só a Security List no console é o erro mais comum: a porta parece
# liberada e nada responde.
echo "→ liberando 80/443 no iptables local"
sudo iptables -I INPUT 5 -p tcp --dport 80  -j ACCEPT
sudo iptables -I INPUT 6 -p tcp --dport 443 -j ACCEPT
sudo netfilter-persistent save 2>/dev/null || sudo apt-get install -y -qq iptables-persistent

# O Postgres e o build de imagem derrubam uma VM sem swap sob pressão.
if [ ! -f /swapfile ]; then
  echo "→ swap de 2G"
  sudo fallocate -l 2G /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

echo "→ diretório da aplicação"
mkdir -p ~/pixie/scripts

cat <<'EOF'

──────────────────────────────────────────────────────────────
VM pronta. Faltam três passos manuais:

  1. Copie .env.example para ~/pixie/.env e preencha os segredos:
       openssl rand -hex 32   # JWT_SECRET e ENCRYPTION_KEY
       openssl rand -hex 24   # ACCESS_CODE_PEPPER
       openssl rand -hex 16   # POSTGRES_PASSWORD

  2. Autentique no OCIR (o token é um Auth Token da OCI, NÃO a senha):
       docker login <regiao>.ocir.io
       # usuário: <namespace>/<seu-usuario>
       # senha:   o Auth Token

  3. Aponte os 3 subdomínios (A record) para o IP público desta VM
     ANTES do primeiro deploy — o Caddy só emite certificado depois que
     o DNS resolve, e o Let's Encrypt limita tentativas por semana.

  Saia e entre de novo no SSH para o grupo `docker` valer.
──────────────────────────────────────────────────────────────
EOF

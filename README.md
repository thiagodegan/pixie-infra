# pixie-infra

Infraestrutura e deploy do Pixie (PixFree). Este repositório é o dono do
`docker-compose.prod.yml`, do reverse proxy e do workflow que atualiza a VM.

Os três aplicativos continuam em repositórios próprios. Cada um constrói e
publica **a sua** imagem, e depois pede a este repositório que atualize
**apenas o seu** serviço na VM.

```
pixie-api ──┐
pixie-company ─┼─► CI próprio: testa → builda arm64 → push OCIR
pixie-vendor ──┘        │
                        └─► repository_dispatch {service, tag}
                                    │
                            pixie-infra / deploy.yml
                                    │  ssh
                                    ▼
                          VM Ampere (OCI always free)
                            Caddy → api | company | vendor
                                     └─► Postgres (volume)
```

Um push no `pixie-vendor` reinicia só o contêiner do vendor. A API e o banco
não são tocados.

## Antes do primeiro deploy

### 1. A VM

Crie uma instância **Ampere A1 (arm64)** — 4 OCPU / 24 GB no always free.
As VMs AMD do free tier têm 1 OCPU e 1 GB, pouco para Postgres mais três
serviços.

> **`Out of host capacity` é comum** no Ampere always-free. Pode levar dias
> tentando; não planeje a data contando com sucesso na primeira tentativa.

Depois de criada, com Ubuntu 22.04 ou 24.04:

```bash
scp scripts/bootstrap-vm.sh ubuntu@<ip>:~
ssh ubuntu@<ip> 'bash bootstrap-vm.sh'
```

O script instala Docker, cria swap e — importante — libera 80/443 no
**iptables local**. A imagem Ubuntu da OCI vem com o firewall fechado *além*
da Security List da VCN. Abrir só a Security List no console é o erro mais
comum: a porta parece liberada e nada responde.

Na VCN, libere 80 e 443 na Security List (ou NSG) da subnet. A porta 22 fica
aberta apenas para as faixas do GitHub Actions e para o seu IP.

### 2. DNS

Aponte os três subdomínios (registro A) para o IP público da VM **antes** do
primeiro deploy. O Caddy só emite certificado depois que o DNS resolve, e o
Let's Encrypt limita tentativas por semana.

Use subdomínios do **mesmo** domínio. O cookie de sessão é `SameSite=Lax`:
entre subdomínios do mesmo domínio registrável ele é enviado normalmente; em
domínios diferentes o navegador o descarta e o login para de funcionar.

### 3. Segredos na VM

```bash
ssh ubuntu@<ip>
cd ~/pixie
# copie o .env.example deste repositório e preencha
openssl rand -hex 32   # JWT_SECRET e ENCRYPTION_KEY
openssl rand -hex 24   # ACCESS_CODE_PEPPER
openssl rand -hex 16   # POSTGRES_PASSWORD
```

**Guarde a `ENCRYPTION_KEY` fora da VM.** Ela cifra os certificados mTLS e os
códigos de acesso dos PDVs: perdê-la torna esses dados irrecuperáveis.

### 4. OCIR

Crie um **Auth Token** (Console → seu usuário → Auth Tokens). Não é a senha.

```bash
docker login <regiao>.ocir.io
# usuário: <namespace>/<seu-usuario>
#          federado: <namespace>/oracleidentitycloudservice/<seu-usuario>
# senha:   o Auth Token
```

O `<namespace>` é o Object Storage Namespace da tenancy (Console → Tenancy
details). A chave de região não é o nome: `sa-saopaulo-1` → `gru.ocir.io`,
`sa-vinhedo-1` → `vcp.ocir.io`.

Faça esse login **também na VM** — é ela que puxa as imagens.

### 5. Configuração no GitHub

Em **cada** repo de aplicação (`pixie-api`, `pixie-company`, `pixie-vendor`):

| Tipo | Nome | Valor |
|---|---|---|
| Variable | `OCIR_REGISTRY` | `gru.ocir.io` |
| Variable | `OCI_NAMESPACE` | namespace da tenancy |
| Secret | `OCIR_USERNAME` | `<namespace>/<usuario>` |
| Secret | `OCIR_TOKEN` | o Auth Token |
| Secret | `INFRA_DISPATCH_TOKEN` | PAT com escrita **só** em `pixie-infra` |

Neste repositório (`pixie-infra`):

| Tipo | Nome | Valor |
|---|---|---|
| Secret | `VM_HOST` | IP público da VM |
| Secret | `VM_USER` | `ubuntu` |
| Secret | `VM_SSH_KEY` | chave privada de deploy (par dedicado, não a sua pessoal) |
| Secret | `VM_SSH_KNOWN_HOSTS` | saída de `ssh-keyscan <ip>` |

`VM_SSH_KNOWN_HOSTS` não é burocracia: sem ele o workflow aceitaria qualquer
host que atenda naquele IP e entregaria a chave privada de deploy.

## Deploy

Automático a cada push na `main` de qualquer um dos três repos.

À mão, incluindo **rollback** para uma tag anterior — aba Actions →
`deploy` → *Run workflow*, escolhendo serviço e tag. As tags são o SHA curto
do commit, então voltar é escolher o SHA que funcionava.

O `scripts/deploy.sh` roda na VM, confirma que o serviço respondeu em até 120s
e **reverte sozinho** se não respondeu. Um deploy que falha e deixa o serviço
morto é pior que um deploy que não aconteceu.

## Backup

```bash
crontab -e
0 3 * * * /home/ubuntu/pixie/scripts/backup-db.sh >> /home/ubuntu/backup.log 2>&1
```

Não há Postgres gerenciado no always free: o banco vive num volume desta VM.
O script valida o dump antes de manter — um arquivo truncado dá falsa
segurança até a hora de restaurar. Mandar as cópias para o Object Storage
(20 GB no always free) é o passo que protege contra perder a instância.

## Operação

```bash
ssh ubuntu@<ip> && cd ~/pixie
docker compose -f docker-compose.prod.yml ps
docker compose -f docker-compose.prod.yml logs -f api
docker compose -f docker-compose.prod.yml exec db psql -U pixie -d pixie
```

As migrations do Prisma rodam no entrypoint da API a cada deploy. Com uma
instância só isso é seguro; ao escalar para várias, elas passam a competir
pela mesma migration e precisam sair para um passo próprio.

## O que este repositório não resolve

- **Sem staging.** Um push na `main` vai direto para produção.
- **Sem monitoramento.** Se um serviço cair fora de um deploy, ninguém é
  avisado. O `restart: unless-stopped` reergue o contêiner, mas não avisa.
- **Uma VM só.** Não há redundância; manutenção é janela de indisponibilidade.

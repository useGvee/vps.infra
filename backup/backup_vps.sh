#!/bin/bash
# Backup diário do VPS -> Oracle Object Storage (bucket incontre-backup), criptografado (GPG AES256).
# Desenho: G17 / I1 (Vector). Cron: 45 3 * * *
#   diário  : banco Supabase sem dados RFB + globals + storage + arquivos com senha + memórias dos agentes
#   domingo : também /IncontreIA (sem temp/deploy/node_modules/.git)
#   dia 1   : cópia do diário em mensal/
# Retenção no bucket: diario 30 dias · semanal 8 semanas · mensal 12 meses. Local: 7 dias.
# Uso: backup_vps.sh [--semanal]   (força a parte semanal)
# Restaurar: ver restaurar.md nesta pasta.
set -euo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

CONF=/home/ubuntu/.config/backup-vps
. "$CONF/s3.env"
SENHA="$CONF/senha_cripto"
LOCAL=/home/ubuntu/backup-vps
LOG=/IncontreIA/Vector/Temp/backup_vps.log
STATUS=/IncontreIA/Vector/Temp/backup_vps.status
DIA=$(date +%F)
WORK="$LOCAL/$DIA"
STG="$LOCAL/.stg-$DIA"
SEMANAL=0; [ "$(date +%u)" = 7 ] && SEMANAL=1; [ "${1:-}" = "--semanal" ] && SEMANAL=1
A=(--aws-sigv4 "aws:amz:$S3_REGION:s3" --user "$S3_ACCESS_KEY:$S3_SECRET_KEY" --retry 3 --retry-delay 20)

log(){ echo "$(date '+%F %T') $*" >> "$LOG"; }
falha(){ log "FALHA: $*"; echo "FALHA $(date '+%F %T') $*" > "$STATUS"; rm -rf "$STG"; exit 1; }
trap 'falha "erro na linha $LINENO"' ERR

cifrar(){ gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-file "$SENHA" \
          --symmetric --cipher-algo AES256 --compress-algo none -o "$1"; }

enviar(){ # arquivo_local chave_no_bucket
  local f="$1" k="$2" tam rem
  curl -sf "${A[@]}" -H "x-amz-content-sha256: UNSIGNED-PAYLOAD" -T "$f" "$S3_ENDPOINT/$S3_BUCKET/$k" -o /dev/null \
    || falha "upload $k"
  tam=$(stat -c %s "$f")
  rem=$(curl -sfI "${A[@]}" "$S3_ENDPOINT/$S3_BUCKET/$k" | tr -d '\r' | awk -F': ' 'tolower($1)=="content-length"{print $2}')
  [ "$tam" = "$rem" ] || falha "tamanho diferente em $k ($tam local, $rem bucket)"
  log "enviado $k ($(numfmt --to=iec "$tam"))"
}

limpar(){ # prefixo dias
  local pre="$1" dias="$2" lim
  lim=$(date -d "-$dias days" +%F)
  curl -sf "${A[@]}" "$S3_ENDPOINT/$S3_BUCKET?list-type=2&prefix=$pre/" | python3 -I -c '
import sys,re
for k in re.findall(r"<Key>([^<]+)</Key>", sys.stdin.read()):
    m=re.search(r"/(\d{4}-\d{2}(?:-\d{2})?)/", k)
    if m: print(m.group(1)+("-01" if len(m.group(1))==7 else ""), k)' |
  while read -r d k; do
    if [[ "$d" < "$lim" ]]; then
      curl -sf "${A[@]}" -X DELETE "$S3_ENDPOINT/$S3_BUCKET/$k" -o /dev/null && log "removido $k"
    fi
  done
}

log "início (semanal=$SEMANAL)"
rm -rf "$STG"; mkdir -p "$STG" "$WORK"

# 1. Banco (sem dados RFB: recuperáveis pela Recarga RFB)
docker exec supabase-db pg_dump -U supabase_admin -d postgres -Fc \
  --exclude-table-data='gvee.rfb_*' --exclude-table-data='gvee.mvwrfb_*' > "$STG/postgres.dump"
docker exec supabase-db pg_dumpall -U supabase_admin --globals-only > "$STG/globals.sql"
docker exec supabase-db psql -U supabase_admin -d postgres -Atc \
  "select n.nspname||'.'||c.relname||';'||c.reltuples::bigint from pg_class c join pg_namespace n on n.oid=c.relnamespace where c.relkind='r' and n.nspname not in ('pg_catalog','information_schema') order by 1" \
  > "$STG/contagem_tabelas.csv"
[ "$(stat -c %s "$STG/postgres.dump")" -gt 1000000 ] || falha "dump pequeno demais"

# 2. Arquivos (storage, senhas, memórias dos agentes)
tar -C / -cf - --exclude='*.jsonl' \
  "${STG#/}" \
  home/ubuntu/supabase/docker/volumes/storage \
  home/ubuntu/projects/GVEE/.env.local \
  home/ubuntu/supabase/docker/.env \
  home/ubuntu/.config/git-segredos/segredos.tsv \
  home/ubuntu/.config/backup-vps/s3.env \
  home/ubuntu/.incontre_db.env \
  Oracle/wallet_dev Oracle/wallet_prd Oracle/wallet_gvee_hom \
  home/ubuntu/.claude/projects 2>>"$LOG" \
  | zstd -q -T0 -10 | cifrar "$WORK/vps-$DIA.tar.zst.gpg"
enviar "$WORK/vps-$DIA.tar.zst.gpg" "diario/$DIA/vps-$DIA.tar.zst.gpg"
[ "$(date +%d)" = 01 ] && enviar "$WORK/vps-$DIA.tar.zst.gpg" "mensal/$(date +%Y-%m)/vps-$DIA.tar.zst.gpg"

# 3. Semanal: pastas dos agentes (projetos, protótipos, binários)
if [ "$SEMANAL" = 1 ]; then
  tar -C / -cf - \
    --exclude='IncontreIA/*/Temp' --exclude='IncontreIA/*/temp' --exclude='IncontreIA/Smart/deploy' \
    --exclude=node_modules --exclude=.git --exclude=.next IncontreIA 2>>"$LOG" \
    | zstd -q -T0 -10 | cifrar "$WORK/agentes-$DIA.tar.zst.gpg"
  enviar "$WORK/agentes-$DIA.tar.zst.gpg" "semanal/$DIA/agentes-$DIA.tar.zst.gpg"
  rm -f "$WORK/agentes-$DIA.tar.zst.gpg"   # grande: não fica cópia local
fi

# 4. Retenção
limpar diario 30; limpar semanal 56; limpar mensal 370
find "$LOCAL" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +7 -exec rm -rf {} +
rm -rf "$STG"

log "OK"
echo "OK $(date '+%F %T') $(du -sh "$WORK" | cut -f1)" > "$STATUS"

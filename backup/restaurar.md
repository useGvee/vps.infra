# Restaurar o backup do VPS (bucket OCI incontre-backup)

Credenciais: `~/.config/backup-vps/s3.env` (vai dentro do próprio backup; cópia da senha de criptografia fora do VPS).
Prefixos: `diario/AAAA-MM-DD/vps-*.tar.zst.gpg` (30 dias), `mensal/AAAA-MM/` (12 meses), `semanal/AAAA-MM-DD/agentes-*` (8 semanas).

```bash
. ~/.config/backup-vps/s3.env
curl -sf --aws-sigv4 "aws:amz:$S3_REGION:s3" --user "$S3_ACCESS_KEY:$S3_SECRET_KEY" \
  "$S3_ENDPOINT/$S3_BUCKET/diario/<DIA>/vps-<DIA>.tar.zst.gpg" -o b.gpg
gpg --batch --pinentry-mode loopback --passphrase-file <arquivo_senha> -d b.gpg | zstd -d | tar -xf -
```
Conteúdo: `home/ubuntu/backup-vps/.stg-<DIA>/` (`postgres.dump` pg_dump -Fc sem dados RFB, `globals.sql`,
`contagem_tabelas.csv`), storage do Supabase, `.env` do app e do Supabase, segredos.tsv, wallets Oracle, memórias dos agentes.

Banco:
- Registro apagado: `create database restore_teste` → `pg_restore -U supabase_admin -d restore_teste --no-owner` → copiar o que sumiu → drop.
  (Erros de pg_cron/graphql no banco de teste são esperados.)
- Banco perdido: Supabase novo → `psql -f globals.sql` → `pg_restore -d postgres --clean --if-exists` → Recarga RFB.

Teste feito em 17/11/2026: 1ª cópia baixada do bucket, restaurada em banco à parte, contagens iguais (adm001, blog010, cad001, auth.users, storage.objects 183 = 183 arquivos).

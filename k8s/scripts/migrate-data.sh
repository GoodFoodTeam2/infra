#!/usr/bin/env bash
# Copie les données de la prod Docker Compose vers le cluster k3s, en écrasant celles du
# cluster. Relançable : une fois pour tester, puis juste avant la bascule.
#
#   k8s/scripts/migrate-data.sh             copie (écrase les données du cluster)
#   k8s/scripts/migrate-data.sh --compare   compare seulement les volumes prod / cluster
#
# - PostgreSQL (catalogue)               pg_dump | pg_restore --clean
# - MongoDB (order, delivery, reporting) mongodump | mongorestore --drop
# - SQL Server (GoodFoodAuth)            BACKUP COPY_ONLY | RESTORE WITH REPLACE
# - Clés Data Protection d'auth          liens de réinitialisation déjà envoyés
# RabbitMQ : rien à copier (files transitoires).
#
# Côté cluster, les microservices sont arrêtés pendant la copie puis redémarrés. Côté prod,
# rien ne s'arrête (sauvegardes à chaud), mais ce qui y est écrit pendant la copie n'est pas
# repris. Les données transitent par SSH, sans être écrites sur le poste.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ADMIN_KEY="${ADMIN_KEY:-$HOME/.ssh/goodfood_admin}"
SSH=(ssh -i "$ADMIN_KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
APPS=(auth catalogue order delivery reporting)

prod_ip=$(terraform -chdir="$ROOT/terraform" output -raw public_ip)
k8s_ip=$(terraform -chdir="$ROOT/k8s/terraform" output -raw public_ip)
prod() { "${SSH[@]}" "ec2-user@$prod_ip" "$@"; }
k8s() { "${SSH[@]}" "ec2-user@$k8s_ip" "$@"; }
kc() { k8s "sudo k3s kubectl -n goodfood $*"; }

# Requête SQL Server dans le conteneur ou le pod (mot de passe lu dans son environnement)
# shellcheck disable=SC2016  # $MSSQL_SA_PASSWORD est développé dans le conteneur, pas ici
SQLCMD='/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -h -1 -W'

counts() {   # $1 = prod|k8s : nombre de lignes / documents par table et collection
  local mongo_js='db.adminCommand({listDatabases:1}).databases.forEach(d=>{ if(["admin","local","config"].includes(d.name)) return; const x=db.getSiblingDB(d.name); x.getCollectionNames().sort().forEach(c=>print(d.name+"."+c, x[c].countDocuments()))})'
  local pg_sql="select 'catalogue.'||relname, n_live_tup from pg_stat_user_tables order by 1"
  local ms_sql="SET NOCOUNT ON; SELECT t.name, SUM(p.rows) FROM GoodFoodAuth.sys.tables t JOIN GoodFoodAuth.sys.partitions p ON p.object_id=t.object_id AND p.index_id<2 GROUP BY t.name ORDER BY 1"
  if [[ $1 == prod ]]; then
    prod -n "docker exec goodfood-catalogue-db-1 psql -U catalogue -d catalogue -tA -F' ' -c \"ANALYZE\" -c \"$pg_sql\"
      docker exec goodfood-mongo-1 mongosh --quiet --eval '$mongo_js'
      docker exec goodfood-auth-db-1 sh -c '$SQLCMD -s \" \" -Q \"$ms_sql\"'"
  else
    k8s -n "K='sudo k3s kubectl -n goodfood exec'
      \$K catalogue-db-0 -- psql -U catalogue -d catalogue -tA -F' ' -c \"ANALYZE\" -c \"$pg_sql\"
      \$K mongo-0 -- mongosh --quiet --eval '$mongo_js'
      \$K auth-db-0 -- sh -c '$SQLCMD -s \" \" -Q \"$ms_sql\"'"
  fi | grep -vE '^(ANALYZE)?$' | sort
}

if [[ ${1:-} == --compare ]]; then
  diff <(counts prod) <(counts k8s) && counts k8s | column -t
  exit
fi

echo "==> Arrêt des microservices du cluster"
kc scale deploy "${APPS[*]}" --replicas=0 >/dev/null </dev/null
kc wait --for=delete pod -l "'app in ($(IFS=,; echo "${APPS[*]}"))'" --timeout=120s >/dev/null </dev/null || true

echo "==> PostgreSQL (catalogue)"
prod "docker exec goodfood-catalogue-db-1 pg_dump -U catalogue -d catalogue -Fc" </dev/null |
  kc exec -i catalogue-db-0 -- pg_restore -U catalogue -d catalogue --clean --if-exists --no-owner --exit-on-error

echo "==> MongoDB (order, delivery, reporting)"
# mongodump ne filtre pas par motif : sauvegarde complète, filtrée à la restauration
prod "docker exec goodfood-mongo-1 mongodump --quiet --archive" </dev/null |
  kc exec -i mongo-0 -- mongorestore --quiet --archive --drop \
    "--nsInclude='order.*'" "--nsInclude='delivery.*'" "--nsInclude='reporting.*'"

echo "==> SQL Server (GoodFoodAuth)"
prod -n "docker exec goodfood-auth-db-1 sh -c 'mkdir -p /var/opt/mssql/backup && $SQLCMD -Q \"BACKUP DATABASE [GoodFoodAuth] TO DISK = N'\''/var/opt/mssql/backup/auth.bak'\'' WITH COPY_ONLY, INIT\" >/dev/null'"
prod "docker exec goodfood-auth-db-1 cat /var/opt/mssql/backup/auth.bak" </dev/null |
  kc exec -i auth-db-0 -- sh -c "'mkdir -p /var/opt/mssql/backup && cat > /var/opt/mssql/backup/auth.bak'"
kc exec auth-db-0 -- sh -c "'$SQLCMD -Q \"IF DB_ID(N'\''GoodFoodAuth'\'') IS NOT NULL ALTER DATABASE [GoodFoodAuth] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; RESTORE DATABASE [GoodFoodAuth] FROM DISK = N'\''/var/opt/mssql/backup/auth.bak'\'' WITH REPLACE; ALTER DATABASE [GoodFoodAuth] SET MULTI_USER;\" >/dev/null && rm -f /var/opt/mssql/backup/auth.bak'" </dev/null
prod -n "docker exec goodfood-auth-db-1 rm -f /var/opt/mssql/backup/auth.bak"

echo "==> Clés Data Protection (auth)"
# Pod jetable qui monte le volume d'auth (arrêté) : y dépose l'archive envoyée par docker cp
kc apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Pod
metadata: { name: migrate-data-protection }
spec:
  restartPolicy: Never
  containers:
    - name: copy
      image: busybox:1.37
      command: [sleep, "600"]
      volumeMounts: [{ name: keys, mountPath: /keys }]
  volumes:
    - name: keys
      persistentVolumeClaim: { claimName: auth-data-protection }
YAML
kc wait --for=condition=Ready pod/migrate-data-protection --timeout=120s >/dev/null </dev/null
prod "docker cp goodfood-auth-1:/home/app/.aspnet/DataProtection-Keys/. -" </dev/null |
  kc exec -i migrate-data-protection -- sh -c "'rm -f /keys/*.xml && tar -x -C /keys && ls /keys'"
kc delete pod migrate-data-protection --now >/dev/null </dev/null

echo "==> Redémarrage des microservices du cluster"
kc scale deploy "${APPS[*]}" --replicas=1 >/dev/null </dev/null
kc rollout status deploy "${APPS[*]}" --timeout=300s >/dev/null </dev/null

echo "==> Comparaison prod / cluster"
diff <(counts prod) <(counts k8s) && echo "   identiques :" && counts k8s | column -t | sed 's/^/   /'

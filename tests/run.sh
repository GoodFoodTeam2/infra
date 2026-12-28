#!/usr/bin/env bash
# Tests de release (SCRUM-164) : stack éphémère, seed, tests E2E (Playwright) et de charge
# (k6). Même script en local et en CI (.github/workflows/release-tests.yml).
#
#   tests/run.sh             tout : build mobile web, stack, seed, E2E, charge, arrêt
#   tests/run.sh up          build mobile web, stack et seed (puis e2e / load à la demande)
#   tests/run.sh e2e         tests E2E sur la stack démarrée
#   tests/run.sh load        tests de charge sur la stack démarrée
#   tests/run.sh down        arrêt et suppression de la stack
#
# Variables :
#   <SERVICE>_TAG   version d'une image (AUTH_TAG, ORDER_TAG, FRONT_WEB_TAG...), latest sinon
#   MOBILE_SRC      dépôt front-mobile (défaut : ../front-mobile à côté du dépôt infra)
#   PROFILE         profil de charge : release (défaut) ou smoke
#   KEEP=1          garder la stack après « tout » (pour déboguer)
#
# Rapports dans tests/.state/report : e2e/ (HTML Playwright), e2e-junit.xml, load.html
# (tableau de bord k6), load-summary.md, summary.md, logs de la stack.
set -euo pipefail

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="$TESTS/.state"
REPORT="$STATE/report"
MOBILE_SRC="${MOBILE_SRC:-$TESTS/../../front-mobile}"
export MOBILE_DIST="$STATE/mobile-web"
PROJECT=goodfood-release-tests
K6_IMAGE=grafana/k6:1.4.2

compose() { docker compose --env-file "$TESTS/test.env" -f "$TESTS/stack.yml" "$@"; }
step() { printf '\n\033[1;33m▸ %s\033[0m\n' "$*"; }

# App mobile en version web : la configuration Metro et les modules de test (tests/mobile)
# sont copiés le temps du build, puis retirés du dépôt front-mobile.
build_mobile() {
  step "App mobile en version web ($MOBILE_SRC)"
  [[ -f $MOBILE_SRC/package.json ]] || { echo "front-mobile introuvable : MOBILE_SRC=$MOBILE_SRC" >&2; exit 1; }
  [[ -e $MOBILE_SRC/metro.config.js ]] && { echo "$MOBILE_SRC/metro.config.js existe déjà : à fusionner avec tests/mobile" >&2; exit 1; }
  cp "$TESTS/mobile/metro.config.js" "$MOBILE_SRC/"
  cp -R "$TESTS/mobile/stubs" "$MOBILE_SRC/release-tests-stubs"
  local status=0
  (
    cd "$MOBILE_SRC"
    [[ -d node_modules && ${CI:-} != true ]] || npm ci --no-audit --no-fund
    # API à la même adresse que l'app : nginx relaie vers Kong (tests/mobile/nginx.conf)
    rm -rf "$MOBILE_DIST"
    EXPO_PUBLIC_API_URL='' npx expo export --platform web --output-dir "$MOBILE_DIST" --clear
  ) || status=$?
  rm -rf "$MOBILE_SRC/metro.config.js" "$MOBILE_SRC/release-tests-stubs"
  return "$status"
}

wait_stack() {
  step "Attente des services (via Kong)"
  local deadline=$((SECONDS + 600)) ok
  while ((SECONDS < deadline)); do
    ok=0
    for service in catalogue order delivery reporting; do
      curl -sf -o /dev/null "http://127.0.0.1:${KONG_PORT:-18000}/$service/v1/health" && ok=$((ok + 1))
    done
    # L'Auth n'a pas de route de santé : une connexion vide doit répondre 400 (et non 503)
    [[ $(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{}' \
      "http://127.0.0.1:${KONG_PORT:-18000}/auth/api/auth/login") == 400 ]] && ok=$((ok + 1))
    if ((ok == 5)); then
      echo "  5 services prêts"
      return
    fi
    sleep 5
  done
  compose ps
  echo "Services pas prêts après 10 min" >&2
  exit 1
}

up() {
  mkdir -p "$REPORT"
  build_mobile
  step "Stack de test (images : ${REGISTRY:-ghcr.io/goodfoodteam2}, latest sauf <SERVICE>_TAG)"
  compose pull --quiet --ignore-buildable
  compose up -d --wait --wait-timeout 600
  compose images
  wait_stack
  step "Données de test"
  node "$TESTS/seed/seed.mjs"
}

e2e() {
  step "Tests E2E (Playwright)"
  cd "$TESTS/e2e"
  [[ -d node_modules ]] || npm ci --no-audit --no-fund
  if [[ ${CI:-} == true ]]; then npx playwright install --with-deps chromium; else npx playwright install chromium; fi
  npx playwright test
}

load() {
  step "Tests de charge (k6, profil ${PROFILE:-release})"
  mkdir -p "$REPORT"
  set -a
  # shellcheck source=/dev/null
  . "$TESTS/test.env"
  set +a
  # Utilisateur courant : k6 écrit ses rapports dans tests/.state/report
  docker run --rm --user "$(id -u):$(id -g)" --network "${PROJECT}_default" \
    -v "$TESTS/load:/load:ro" -v "$STATE:/state:ro" -v "$REPORT:/report" \
    -e PROFILE="${PROFILE:-release}" -e JWT_SIGNING_KEY -e PAYMENT_WEBHOOK_SECRET \
    -e K6_NO_USAGE_REPORT=true -e K6_WEB_DASHBOARD=true -e K6_WEB_DASHBOARD_EXPORT=/report/load.html \
    "$K6_IMAGE" run --quiet /load/release.js
}

down() {
  step "Arrêt de la stack"
  compose down -v --remove-orphans
}

# Résumé (aussi affiché dans l'onglet Summary de GitHub Actions)
summary() {
  local e2e_status=$1 load_status=$2 file="$REPORT/summary.md"
  {
    echo "# Tests de release"
    echo
    echo "| Suite | Résultat |"
    echo "| --- | --- |"
    echo "| E2E (Playwright) | $([[ $e2e_status == 0 ]] && echo '✅ réussis' || echo '❌ en échec') |"
    echo "| Charge (k6) | $([[ $load_status == 0 ]] && echo '✅ seuils respectés' || echo '❌ en échec') |"
    echo
    if [[ -f $REPORT/e2e-junit.xml ]]; then
      python3 - "$REPORT/e2e-junit.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
suites = [root] if root.tag == "testsuite" else root.findall("testsuite")
total = sum(int(s.get("tests", 0)) for s in suites)
failed = sum(int(s.get("failures", 0)) + int(s.get("errors", 0)) for s in suites)
skipped = sum(int(s.get("skipped", 0)) for s in suites)
print(f"E2E : {total} tests, {failed} en échec, {skipped} ignorés.\n")
for suite in suites:
    for case in suite.findall("testcase"):
        mark = "❌" if case.find("failure") is not None or case.find("error") is not None else "✅"
        print(f"- {mark} {case.get('classname', '')} › {case.get('name')}")
print()
PY
    fi
    [[ -f $REPORT/load-summary.md ]] && cat "$REPORT/load-summary.md"
    echo
    echo "Rapports détaillés : artefact « release-tests-report » (e2e/index.html, load.html)."
  } >"$file"
  [[ -n ${GITHUB_STEP_SUMMARY:-} ]] && cat "$file" >>"$GITHUB_STEP_SUMMARY"
  return 0
}

all() {
  rm -rf "$REPORT"
  mkdir -p "$REPORT"
  # Stack arrêtée quoi qu'il arrive (sauf KEEP=1), logs conservés pour le rapport
  trap 'compose logs --no-color --timestamps >"$REPORT/stack.log" 2>&1 || true; [[ ${KEEP:-} == 1 ]] || down' EXIT
  up
  local e2e_status=0 load_status=0
  (e2e) || e2e_status=$?
  (load) || load_status=$?
  summary "$e2e_status" "$load_status"
  ((e2e_status == 0 && load_status == 0)) || { echo "Tests de release en échec (E2E : $e2e_status, charge : $load_status)" >&2; exit 1; }
  step "Tests de release réussis"
}

case "${1:-all}" in
  all | up | e2e | load | down) "${1:-all}" ;;
  *) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac

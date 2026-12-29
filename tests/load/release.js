// Tests de charge de release (SCRUM-164), via Kong, sur la stack éphémère seedée :
//   - catalogue : clients qui parcourent les restaurants, leur carte et les créneaux ;
//   - commande : clients qui remplissent un panier, commandent et paient (paiement simulé,
//     confirmé par le webhook signé, comme Stripe) ;
//   - suivi : clients qui suivent une commande en cours (commande, course, position).
// Les trois scénarios tournent en même temps. Seuils : voir THRESHOLDS ; un seuil dépassé fait
// échouer k6, donc la release.
//
// Chaque client simulé a son identité (jeton signé avec la clé de la stack de test) et son
// IP (X-Forwarded-For, cru par Kong depuis le réseau Docker) : les limites de débit de Kong
// (par utilisateur pour les commandes, par IP ailleurs) s'appliquent comme en vrai, sans
// faire passer tous les clients pour un seul.
//
// Profil : PROFILE=smoke (vérification rapide) ou release (défaut, ~3 min).
import http from 'k6/http';
import { check, sleep } from 'k6';
import crypto from 'k6/crypto';
import encoding from 'k6/encoding';
import { Counter, Trend } from 'k6/metrics';
import exec from 'k6/execution';

const BASE_URL = __ENV.BASE_URL || 'http://kong:8000';
const JWT_SIGNING_KEY = __ENV.JWT_SIGNING_KEY;
const PAYMENT_WEBHOOK_SECRET = __ENV.PAYMENT_WEBHOOK_SECRET;
const seed = JSON.parse(open('/state/seed.json'));

const PROFILES = {
  smoke: { catalogue: 3, order: 1, tracking: 2, ramp: '10s', hold: '20s' },
  release: { catalogue: 25, order: 6, tracking: 12, ramp: '30s', hold: '2m' },
};
const profile = PROFILES[__ENV.PROFILE || 'release'];
const stages = (target) => [
  { duration: profile.ramp, target },
  { duration: profile.hold, target },
  { duration: '10s', target: 0 },
];

const THRESHOLDS = {
  // Erreurs : moins de 1 % des requêtes, aucune 5xx, 99 % des vérifications passées
  http_req_failed: ['rate<0.01'],
  server_errors: ['count==0'],
  checks: ['rate>0.99'],
  // Temps de réponse par parcours (Kong compris)
  'http_req_duration{scenario:catalogue}': ['p(95)<800', 'p(99)<1500'],
  'http_req_duration{scenario:order}': ['p(95)<1500', 'p(99)<3000'],
  'http_req_duration{scenario:tracking}': ['p(95)<800', 'p(99)<1500'],
  // Commande complète (panier → commande → paiement accepté)
  order_placed_duration: ['p(95)<5000'],
  orders_paid: ['count>0'],
};

export const options = {
  scenarios: {
    catalogue: { executor: 'ramping-vus', exec: 'browseCatalogue', startVUs: 0, stages: stages(profile.catalogue) },
    order: { executor: 'ramping-vus', exec: 'placeOrder', startVUs: 0, stages: stages(profile.order) },
    tracking: { executor: 'ramping-vus', exec: 'trackDelivery', startVUs: 0, stages: stages(profile.tracking) },
  },
  thresholds: THRESHOLDS,
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  setupTimeout: '120s',
};

const serverErrors = new Counter('server_errors');
const ordersPaid = new Counter('orders_paid');
const orderPlaced = new Trend('order_placed_duration', true);

/* ----------------------------------------------------------------------------- outils -- */

const b64url = (value) => encoding.b64encode(JSON.stringify(value), 'rawurl');

function uuid() {
  const hex = crypto.hexEncode(crypto.randomBytes(16));
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-a${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

/** Jeton client signé comme ceux de l'Auth (HS256). */
function clientToken(sub) {
  const now = Math.floor(Date.now() / 1000);
  const unsigned = `${b64url({ alg: 'HS256', typ: 'JWT' })}.${b64url({
    sub, jti: uuid(), email: `load.${sub.slice(0, 8)}@release-tests.local`, given_name: 'Charge', family_name: 'Client',
    role: 'Client', nbf: now - 5, iat: now - 5, exp: now + 3600, iss: 'GoodFood.Auth', aud: 'GoodFood.Services',
  })}`;
  return `${unsigned}.${crypto.hmac('sha256', JWT_SIGNING_KEY, unsigned, 'base64rawurl')}`;
}

/** IP du client simulé, stable pour un utilisateur virtuel. */
function clientIp() {
  const id = exec.vu.idInTest;
  return `10.${100 + (id >> 16)}.${(id >> 8) & 255}.${id & 255 || 1}`;
}

function params(name, token, extra = {}) {
  return {
    headers: {
      Accept: 'application/json',
      'Content-Type': 'application/json',
      'X-Forwarded-For': clientIp(),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    tags: { name },
    ...extra,
  };
}

function expect(response, name, ...statuses) {
  const expected = statuses.length ? statuses : [200];
  if (response.status >= 500) serverErrors.add(1, { name });
  return check(response, { [`${name} : ${expected.join(' ou ')}`]: (r) => expected.includes(r.status) }, { name });
}

const pick = (list) => list[Math.floor(Math.random() * list.length)];
const today = () => new Date().toISOString().slice(0, 10);

const customer = (sub) => ({ firstName: 'Charge', lastName: 'Client', email: `load.${sub.slice(0, 8)}@release-tests.local`, phone: '+33612345678' });
const shippingAddress = { line1: '18 rue de la Folie-Méricourt', postalCode: '75011', city: 'Paris', countryIsoCode: 'FR' };

/** Panier → commande → paiement → webhook ; renvoie la commande payée (ou null). */
function orderAndPay(sub, token) {
  const product = pick(seed.products);
  let response = http.post(
    `${BASE_URL}/order/v1/cart/items`,
    JSON.stringify({ restaurantId: seed.restaurant.id, productId: product.id, quantity: 1 + Math.floor(Math.random() * 3) }),
    params('POST /cart/items', token),
  );
  if (!expect(response, 'ajout au panier', 200, 201)) return null;

  response = http.post(`${BASE_URL}/order/v1/orders`, JSON.stringify({ customer: customer(sub), shippingAddress }), params('POST /orders', token));
  if (!expect(response, 'commande', 201)) return null;
  const order = response.json();

  response = http.post(`${BASE_URL}/order/v1/orders/${order.id}/payments`, null, params('POST /orders/:id/payments', token));
  if (!expect(response, 'paiement', 201)) return null;
  const payment = response.json();

  const payload = JSON.stringify({ id: `fake_evt_${uuid()}`, type: 'payment.succeeded', providerPaymentId: `fake_pi_${payment.id}` });
  response = http.post(`${BASE_URL}/order/v1/payments/webhook`, payload, {
    headers: { 'Content-Type': 'application/json', 'x-fake-signature': crypto.hmac('sha256', PAYMENT_WEBHOOK_SECRET, payload, 'hex') },
    tags: { name: 'POST /payments/webhook' },
  });
  if (!check(response, { 'webhook : 2xx': (r) => r.status >= 200 && r.status < 300 })) return null;
  return order;
}

/* ------------------------------------------------------------------------- scénarios -- */

/** Commandes payées suivies par le scénario « suivi ». */
export function setup() {
  const orders = [];
  for (let index = 0; index < Math.max(profile.tracking, 2); index += 1) {
    const sub = uuid();
    const token = clientToken(sub);
    const order = orderAndPay(sub, token);
    if (order) orders.push({ id: order.id, token });
  }
  if (orders.length === 0) throw new Error('Aucune commande payée pour le suivi : la stack ne répond pas');
  return { orders };
}

export function browseCatalogue() {
  let response = http.get(`${BASE_URL}/catalogue/v1/restaurants?limit=20`, params('GET /restaurants'));
  expect(response, 'liste des restaurants');
  http.get(`${BASE_URL}/catalogue/v1/cuisine-types`, params('GET /cuisine-types'));
  sleep(1 + Math.random());

  const restaurant = pick(seed.restaurants);
  const responses = http.batch([
    ['GET', `${BASE_URL}/catalogue/v1/restaurants/${restaurant.slug}`, null, params('GET /restaurants/:slug')],
    ['GET', `${BASE_URL}/catalogue/v1/restaurants/${restaurant.slug}/products`, null, params('GET /restaurants/:slug/products')],
    ['GET', `${BASE_URL}/delivery/v1/restaurants/${restaurant.slug}/delivery-slots?date=${today()}`, null, params('GET /delivery-slots')],
  ]);
  expect(responses[0], 'fiche restaurant');
  expect(responses[1], 'carte');
  expect(responses[2], 'créneaux');
  sleep(1 + Math.random() * 2);

  response = http.get(`${BASE_URL}/catalogue/v1/restaurants?limit=20&search=pizza`, params('GET /restaurants?search'));
  expect(response, 'recherche');
  sleep(1);
}

export function placeOrder() {
  const sub = uuid();
  const token = clientToken(sub);
  const started = Date.now();
  const order = orderAndPay(sub, token);
  if (!order) return;

  // Paiement accepté (webhook traité par la Commande)
  for (let attempt = 0; attempt < 10; attempt += 1) {
    const response = http.get(`${BASE_URL}/order/v1/orders/${order.id}`, params('GET /orders/:id', token));
    if (response.status === 200 && response.json('status') === 'paid') {
      orderPlaced.add(Date.now() - started);
      ordersPaid.add(1);
      break;
    }
    sleep(0.5);
  }
  sleep(2 + Math.random() * 2);
}

export function trackDelivery(data) {
  const { id, token } = data.orders[exec.vu.idInTest % data.orders.length];
  const order = http.get(`${BASE_URL}/order/v1/orders/${id}`, params('GET /orders/:id', token));
  expect(order, 'suivi de commande');
  const delivery = http.get(`${BASE_URL}/delivery/v1/orders/${id}/delivery`, params('GET /orders/:id/delivery', token));
  expect(delivery, 'suivi de course');
  if (delivery.status === 200) {
    const tracking = http.get(`${BASE_URL}/delivery/v1/deliveries/${delivery.json('id')}/tracking`, params('GET /deliveries/:id/tracking', token, { responseCallback: http.expectedStatuses(200, 404, 409) }));
    // Position du livreur : 200, ou 404/409 tant qu'aucun livreur n'est parti
    if (tracking.status >= 500) serverErrors.add(1, { name: 'position du livreur' });
    check(tracking, { 'position du livreur : réponse attendue': (r) => [200, 404, 409].includes(r.status) });
  }
  // Rythme de rafraîchissement des écrans de suivi
  sleep(3);
}

/* ------------------------------------------------------------------------------ rapport -- */

export function handleSummary(data) {
  const metric = (name, stat) => data.metrics[name]?.values?.[stat];
  const ms = (value) => (value === undefined ? '-' : `${Math.round(value)} ms`);
  const lines = [
    '## Tests de charge (k6)',
    '',
    `Profil : ${__ENV.PROFILE || 'release'} · ${metric('http_reqs', 'count') ?? 0} requêtes · ${metric('orders_paid', 'count') ?? 0} commandes payées`,
    '',
    '| Parcours | p95 | p99 | Seuils |',
    '| --- | --- | --- | --- |',
    ...['catalogue', 'order', 'tracking'].map((scenario) => {
      const key = `http_req_duration{scenario:${scenario}}`;
      const ok = data.metrics[key]?.thresholds && Object.values(data.metrics[key].thresholds).every((t) => t.ok);
      return `| ${scenario} | ${ms(metric(key, 'p(95)'))} | ${ms(metric(key, 'p(99)'))} | ${ok ? '✅' : '❌'} |`;
    }),
    '',
    `Erreurs HTTP : ${((metric('http_req_failed', 'rate') ?? 0) * 100).toFixed(2)} % · 5xx : ${metric('server_errors', 'count') ?? 0} · vérifications : ${((metric('checks', 'rate') ?? 0) * 100).toFixed(2)} %`,
    '',
    '| Seuil | Résultat |',
    '| --- | --- |',
    ...Object.entries(data.metrics).flatMap(([name, value]) =>
      Object.entries(value.thresholds ?? {}).map(([rule, result]) => `| \`${name}\` ${rule} | ${result.ok ? '✅' : '❌'} |`),
    ),
    '',
  ];
  return {
    '/report/load-summary.md': lines.join('\n'),
    '/report/load-summary.json': JSON.stringify(data, null, 2),
    stdout: `${lines.join('\n')}\n`,
  };
}

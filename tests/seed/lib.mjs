// Outils communs du seed et des tests E2E : secrets de la stack de test, appels à Kong,
// jetons signés comme ceux de l'Auth et webhook du prestataire de paiement simulé.

import { createHmac, randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const TESTS = join(dirname(fileURLToPath(import.meta.url)), '..');

export const env = Object.fromEntries(
  readFileSync(join(TESTS, 'test.env'), 'utf8')
    .split('\n')
    .filter((line) => line && !line.startsWith('#') && line.includes('='))
    .map((line) => [line.slice(0, line.indexOf('=')), line.slice(line.indexOf('=') + 1)]),
);

export const kong = `http://127.0.0.1:${process.env.KONG_PORT ?? 18000}`;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Appel à Kong. Chaque appel se présente avec sa propre IP (X-Forwarded-For, cru par Kong
 * depuis le réseau Docker) : les limites de débit par IP ne mélangent pas seed et tests.
 * Une réponse 429 est rejouée après le délai indiqué.
 */
export async function request(method, path, { token, body, expected = [200, 201, 204] } = {}) {
  for (let attempt = 0; ; attempt += 1) {
    const response = await fetch(`${kong}${path}`, {
      method,
      headers: {
        Accept: 'application/json',
        'X-Forwarded-For': `10.250.${Math.floor(Math.random() * 250)}.${Math.floor(Math.random() * 250) + 1}`,
        ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (response.status === 429 && attempt < 3) {
      await sleep(Number(response.headers.get('Retry-After') ?? 10) * 1000 + 200);
      continue;
    }
    const text = await response.text();
    if (!expected.includes(response.status)) {
      throw new Error(`${method} ${path} → ${response.status} ${text.slice(0, 500)}`);
    }
    return { status: response.status, data: text ? JSON.parse(text) : undefined };
  }
}

const base64url = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');

/** Jeton d'accès signé avec la clé de la stack de test, comme ceux de l'Auth. */
export function mintToken({ sub, role, email, restaurantId, firstName = 'Test', lastName = role }) {
  const now = Math.floor(Date.now() / 1000);
  const payload = {
    sub,
    jti: randomUUID(),
    email,
    given_name: firstName,
    family_name: lastName,
    role,
    ...(restaurantId ? { restaurant_id: restaurantId } : {}),
    nbf: now - 5,
    iat: now - 5,
    exp: now + 2 * 3600,
    iss: 'GoodFood.Auth',
    aud: 'GoodFood.Services',
  };
  const unsigned = `${base64url({ alg: 'HS256', typ: 'JWT' })}.${base64url(payload)}`;
  const signature = createHmac('sha256', env.JWT_SIGNING_KEY).update(unsigned).digest('base64url');
  return `${unsigned}.${signature}`;
}

/**
 * Notification du prestataire de paiement simulé (Commande, PAYMENT_PROVIDER=fake) : paiement
 * accepté ou refusé, signée HMAC-SHA256 avec PAYMENT_WEBHOOK_SECRET, via Kong comme Stripe.
 */
export async function paymentWebhook(paymentId, type = 'payment.succeeded') {
  const payload = JSON.stringify({ id: `fake_evt_${randomUUID()}`, type, providerPaymentId: `fake_pi_${paymentId}` });
  const response = await fetch(`${kong}/order/v1/payments/webhook`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'x-fake-signature': createHmac('sha256', env.PAYMENT_WEBHOOK_SECRET).update(payload).digest('hex'),
    },
    body: payload,
  });
  if (!response.ok) throw new Error(`Webhook de paiement refusé : ${response.status} ${await response.text()}`);
}

// Données du seed et raccourcis API des parcours E2E : préparer un état (commande payée,
// prête...) par l'API pour tester un front sur son propre parcours.
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { expect, type Page } from '@playwright/test';
// @ts-expect-error module JavaScript partagé avec le seed
import { mintToken, paymentWebhook, request } from '../../seed/lib.mjs';

export { mintToken, paymentWebhook, request };

type Account = { id: string; email: string; password: string; firstName: string; lastName: string; role: string };
export const seed: {
  accounts: Record<'admin' | 'franchise' | 'courier', Account>;
  restaurant: { id: string; slug: string; name: string };
  products: { id: string; name: string; priceCents: number }[];
  restaurants: { id: string; slug: string }[];
} = JSON.parse(readFileSync(new URL('../../.state/seed.json', import.meta.url), 'utf8'));

export const tokens = {
  admin: () => mintToken({ sub: seed.accounts.admin.id, role: 'Admin', email: seed.accounts.admin.email }),
  franchise: () =>
    mintToken({ sub: seed.accounts.franchise.id, role: 'Franchise', email: seed.accounts.franchise.email, restaurantId: seed.restaurant.id }),
  courier: () => mintToken({ sub: seed.accounts.courier.id, role: 'Courier', email: seed.accounts.courier.email }),
};

/** Client de test unique : e-mail et mot de passe pour l'inscription par un front. */
export function newClient() {
  const tag = randomUUID().slice(0, 8);
  return { firstName: 'Léa', lastName: `Test${tag}`, email: `client.${tag}@release-tests.local`, password: 'Client-Tests-2026!', phone: '+33612345678' };
}

export const shippingAddress = { line1: '18 rue de la Folie-Méricourt', postalCode: '75011', city: 'Paris', countryIsoCode: 'FR' };

/** Interroge jusqu'à ce que `check` renvoie une valeur (événements traités via RabbitMQ). */
export async function eventually<T>(read: () => Promise<T>, check: (value: T) => boolean, what: string, timeoutMs = 30_000) {
  const deadline = Date.now() + timeoutMs;
  let last: T | undefined;
  while (Date.now() < deadline) {
    try {
      last = await read();
      if (check(last)) return last;
    } catch {
      // service ou ressource pas encore prêts
    }
    await new Promise((resolve) => setTimeout(resolve, 1_000));
  }
  throw new Error(`${what} : délai dépassé (dernier état : ${JSON.stringify(last)?.slice(0, 300)})`);
}

/** Commande payée d'un client fictif, sur le restaurant de test (préparation par l'API). */
export async function createPaidOrder(quantity = 1) {
  const clientId = randomUUID();
  const email = `api.${clientId.slice(0, 8)}@release-tests.local`;
  const token = mintToken({ sub: clientId, role: 'Client', email });
  await request('POST', '/order/v1/cart/items', {
    token,
    body: { restaurantId: seed.restaurant.id, productId: seed.products[0].id, quantity },
  });
  const { data: order } = await request('POST', '/order/v1/orders', {
    token,
    body: { customer: { firstName: 'Api', lastName: 'Client', email, phone: '+33612345678' }, shippingAddress },
  });
  const { data: payment } = await request('POST', `/order/v1/orders/${order.id}/payments`, { token });
  await paymentWebhook(payment.id);
  await eventually(() => getOrder(order.id, token), (o) => o.status === 'paid', 'Commande payée');
  return { order, token };
}

export async function getOrder(orderId: string, token: string) {
  return (await request('GET', `/order/v1/orders/${orderId}`, { token })).data;
}

export async function setOrderStatus(orderId: string, status: 'preparing' | 'completed') {
  await request('PATCH', `/order/v1/back-office/restaurants/${seed.restaurant.id}/orders/${orderId}/status`, {
    token: tokens.franchise(),
    body: { status },
  });
}

export async function getDelivery(orderId: string, token: string) {
  return (await request('GET', `/delivery/v1/orders/${orderId}/delivery`, { token })).data;
}

/** Paiement simulé : attend la création du paiement par le front, puis le confirme (webhook). */
export async function confirmNextPayment(page: Page, trigger: () => Promise<void>) {
  const created = page.waitForResponse(
    (response) => response.request().method() === 'POST' && /\/order\/v1\/orders\/[^/]+\/payments$/.test(response.url()),
  );
  await trigger();
  const response = await created;
  expect(response.status(), 'création du paiement').toBe(201);
  const payment = await response.json();
  expect(payment.provider).toBe('fake');
  await paymentWebhook(payment.id);
  return payment;
}

// Parcours critiques inter-services, par l'API publique (Kong) : chaque étape déclenche des
// événements RabbitMQ (commande → livraison → commande, statistiques du Reporting).
import { randomUUID } from 'node:crypto';
import { expect, test } from '@playwright/test';
import {
  createPaidOrder, eventually, getDelivery, getOrder, mintToken, request, seed, setOrderStatus, tokens,
} from './support';

test.describe('Auth', () => {
  test('inscription, connexion, renouvellement et profil', async () => {
    const tag = randomUUID().slice(0, 8);
    const account = { email: `api.auth.${tag}@release-tests.local`, password: 'Api-Auth-Tests-2026!', firstName: 'Api', lastName: 'Auth' };
    await request('POST', '/auth/api/auth/register', { body: account, expected: [200, 201] });
    const { data: session } = await request('POST', '/auth/api/auth/login', {
      body: { email: account.email, password: account.password },
    });
    expect(session.accessToken).toBeTruthy();
    const { data: refreshed } = await request('POST', '/auth/api/auth/refresh', { body: { refreshToken: session.refreshToken } });
    expect(refreshed.accessToken).toBeTruthy();
    const { data: me } = await request('GET', '/auth/api/auth/me', { token: refreshed.accessToken });
    expect(me.email).toBe(account.email);
    await request('POST', '/auth/api/auth/login', { body: { email: account.email, password: 'mauvais' }, expected: [401] });
  });

  test('Kong refuse les jetons absents, invalides ou d’un autre rôle', async () => {
    const client = mintToken({ sub: randomUUID(), role: 'Client', email: 'role@release-tests.local' });
    await request('GET', '/order/v1/orders', { expected: [401] });
    await request('GET', '/order/v1/orders', { token: `${client}x`, expected: [401] });
    await request('GET', '/catalogue/v1/back-office/restaurants', { token: client, expected: [403] });
    await request('GET', '/reporting/v1/statistics/activity', { token: client, expected: [403] });
    await request('POST', `/delivery/v1/deliveries/${randomUUID()}/claim`, { token: client, expected: [403] });
  });
});

test('catalogue : restaurants, carte et créneaux de livraison', async () => {
  const { data: list } = await request('GET', '/catalogue/v1/restaurants?limit=50');
  expect(list.total).toBeGreaterThanOrEqual(11);
  const { data: restaurant } = await request('GET', `/catalogue/v1/restaurants/${seed.restaurant.slug}`);
  expect(restaurant.id).toBe(seed.restaurant.id);
  const { data: products } = await request('GET', `/catalogue/v1/restaurants/${seed.restaurant.slug}/products`);
  const names = (products.items ?? products).map((product: { name: string }) => product.name);
  expect(names).toEqual(expect.arrayContaining(seed.products.map((product) => product.name)));
  const date = new Date().toLocaleDateString('sv-SE', { timeZone: 'Europe/Paris' });
  const { data: slots } = await request('GET', `/delivery/v1/restaurants/${seed.restaurant.slug}/delivery-slots?date=${date}`);
  expect(slots.timezone).toBe('Europe/Paris');
});

test('commande → paiement → préparation → livraison → statistiques', async () => {
  const { order, token } = await createPaidOrder(2);
  expect(order.orderNumber).toMatch(/^GF-\d{8}-/);

  // La Livraison crée la course à la réception de order.paid
  const scheduled = await eventually(() => getDelivery(order.id, token), (d) => Boolean(d?.id), 'Course créée');

  await setOrderStatus(order.id, 'preparing');
  await setOrderStatus(order.id, 'completed');
  await eventually(() => getDelivery(order.id, token), (d) => d.status === 'ready', 'Course prête');

  const courier = tokens.courier();
  await request('POST', `/delivery/v1/deliveries/${scheduled.id}/claim`, { token: courier });
  await request('POST', `/delivery/v1/deliveries/${scheduled.id}/status`, { token: courier, body: { status: 'in_delivery' } });
  await request('POST', `/delivery/v1/deliveries/${scheduled.id}/status`, { token: courier, body: { status: 'delivered' } });

  // Retour de la Livraison vers la Commande (delivery.delivered)
  await eventually(() => getOrder(order.id, token), (o) => o.status === 'delivered', 'Commande livrée');

  // Le Reporting compte la commande, le paiement et la livraison
  await eventually(
    async () =>
      (await request('GET', `/reporting/v1/statistics/activity?restaurantId=${seed.restaurant.id}`, { token: tokens.admin() })).data.totals,
    (totals) => totals.orders.paid >= 1 && totals.deliveries.delivered >= 1 && totals.payments.acceptedAmountCents >= order.grandTotalCents,
    'Statistiques à jour',
  );
});

test('annulation d’une commande non payée', async () => {
  const token = mintToken({ sub: randomUUID(), role: 'Client', email: 'cancel@release-tests.local' });
  await request('POST', '/order/v1/cart/items', {
    token,
    body: { restaurantId: seed.restaurant.id, productId: seed.products[1].id, quantity: 1 },
  });
  const { data: order } = await request('POST', '/order/v1/orders', {
    token,
    body: {
      customer: { firstName: 'Api', lastName: 'Cancel', email: 'cancel@release-tests.local', phone: '+33612345678' },
      shippingAddress: { line1: '1 rue A', postalCode: '75011', city: 'Paris', countryIsoCode: 'FR' },
    },
  });
  await request('POST', `/order/v1/orders/${order.id}/cancel`, { token });
  expect((await getOrder(order.id, token)).status).toBe('cancelled');
});

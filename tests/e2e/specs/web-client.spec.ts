// Front client web (front-web) : inscription, catalogue, panier, commande, paiement simulé et
// suivi jusqu'à la livraison (préparation et course faites par l'API).
import { expect, test } from '@playwright/test';
import { confirmNextPayment, eventually, getDelivery, newClient, request, seed, setOrderStatus, tokens } from './support';

test('un client s’inscrit, commande, paie et suit sa livraison', async ({ page }) => {
  const client = newClient();

  await test.step('inscription (connexion automatique)', async () => {
    await page.goto('/inscription');
    await page.getByLabel('Prénom').fill(client.firstName);
    await page.getByLabel('Nom', { exact: true }).fill(client.lastName);
    await page.getByLabel('Adresse e-mail').fill(client.email);
    await page.getByLabel(/^Mot de passe/).fill(client.password);
    await page.getByLabel('Confirmer le mot de passe').fill(client.password);
    await page.getByRole('button', { name: 'Créer mon compte' }).click();
    await expect(page).not.toHaveURL(/inscription/);
  });

  await test.step('catalogue : liste, recherche et carte du restaurant', async () => {
    await page.goto('/restaurants');
    await expect(page.locator('a.restaurant-card').first()).toBeVisible();
    await page.getByLabel('Restaurant ou plat').fill('Release Tests');
    await page.getByRole('link', { name: new RegExp(seed.restaurant.name) }).click();
    await expect(page).toHaveURL(new RegExp(`/restaurants/${seed.restaurant.slug}$`));
    await page.getByRole('link', { name: new RegExp(seed.products[0].name) }).click();
  });

  await test.step('panier', async () => {
    const added = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().endsWith('/order/v1/cart/items'));
    await page.getByRole('button', { name: /^Ajouter/ }).click();
    expect((await added).ok(), 'ajout au panier').toBe(true);
    await page.goto('/panier');
    await expect(page.getByText(seed.products[0].name)).toBeVisible();
    await page.getByRole('link', { name: 'Continuer vers la commande' }).click();
    await expect(page).toHaveURL(/\/commande$/);
  });

  let orderId = '';
  await test.step('commande : coordonnées, adresse et créneau', async () => {
    await page.getByLabel('Prénom').fill(client.firstName);
    await page.getByLabel('Nom', { exact: true }).fill(client.lastName);
    await page.getByLabel('Adresse e-mail').fill(client.email);
    await page.getByLabel('Téléphone').fill(client.phone);
    await page.getByLabel('Adresse', { exact: true }).fill('18 rue de la Folie-Méricourt');
    await page.getByLabel('Code postal').fill('75011');
    await page.getByLabel('Ville').fill('Paris');
    const slots = page.locator('input[name="slot"]');
    // Après le dernier créneau du jour (vers minuit), on prend le lendemain
    if (!(await slots.first().isVisible({ timeout: 10_000 }).catch(() => false))) {
      await page.locator('input[name="date"]').nth(1).check();
    }
    await slots.first().check();
    await page.getByRole('button', { name: 'Continuer vers le paiement' }).click();
    await expect(page).toHaveURL(/\/commandes\/[^/]+\/paiement$/);
    orderId = page.url().split('/commandes/')[1].split('/')[0];
  });

  await test.step('paiement (prestataire simulé, confirmé par webhook)', async () => {
    await confirmNextPayment(page, () => page.getByRole('button', { name: /^Payer/ }).click());
    await expect(page).toHaveURL(new RegExp(`/commandes/${orderId}$`));
  });

  await test.step('suivi : préparation, course et livraison', async () => {
    await setOrderStatus(orderId, 'preparing');
    await setOrderStatus(orderId, 'completed');
    const admin = tokens.admin();
    const delivery = await eventually(() => getDelivery(orderId, admin), (d) => d.status === 'ready', 'Course prête');
    const courier = tokens.courier();
    await request('POST', `/delivery/v1/deliveries/${delivery.id}/claim`, { token: courier });
    await request('POST', `/delivery/v1/deliveries/${delivery.id}/status`, { token: courier, body: { status: 'in_delivery' } });
    await request('POST', `/delivery/v1/deliveries/${delivery.id}/status`, { token: courier, body: { status: 'delivered' } });
    // La Commande passe « livrée » à la réception de delivery.delivered (RabbitMQ)
    await page.goto('/commandes');
    await expect(async () => {
      await page.reload();
      await expect(page.getByText(/^Livrée$/i).first()).toBeVisible({ timeout: 2_000 });
    }).toPass({ timeout: 30_000 });
    await page.getByRole('link', { name: /GF-/ }).first().click();
    await expect(page.getByText(/livrée/i).first()).toBeVisible();
  });
});

test('connexion : mot de passe refusé puis accepté', async ({ page }) => {
  const client = newClient();
  await request('POST', '/auth/api/auth/register', {
    body: { email: client.email, password: client.password, firstName: client.firstName, lastName: client.lastName },
    expected: [200, 201],
  });
  await page.goto('/connexion');
  await page.getByLabel('Adresse e-mail').fill(client.email);
  await page.getByLabel('Mot de passe').fill('Mauvais-Mot-2026!');
  await page.getByRole('button', { name: /connecter/i }).click();
  await expect(page.getByRole('alert')).toBeVisible();
  await page.getByLabel('Mot de passe').fill(client.password);
  await page.getByRole('button', { name: /connecter/i }).click();
  await expect(page).not.toHaveURL(/connexion/);
  await page.goto('/commandes');
  await expect(page).toHaveURL(/\/commandes$/);
});

// App mobile client (front-mobile, version web) : connexion, carte d'un restaurant, panier,
// commande avec créneau et paiement simulé, puis suivi de la commande.
// La liste des restaurants de l'app est encore une sélection fixe (src/catalogue/
// mockRestaurants.ts) dont les slugs sont ceux du seed du Catalogue ; la carte, les créneaux,
// la commande et le paiement passent par l'API.
import { expect, test, type Page } from '@playwright/test';
import { confirmNextPayment, newClient, request } from './support';

const RESTAURANT = /Le Comptoir d'Oberkampf/;

/** Premier jour de la semaine qui propose un créneau, puis son premier créneau. */
async function chooseSlot(page: Page) {
  const days = page.getByText(/^(lun|mar|mer|jeu|ven|sam|dim)\. \d{1,2} /);
  const slots = page.getByText(/^\d{2}:\d{2} – \d{2}:\d{2}$/);
  await expect(days.first()).toBeVisible();
  for (let index = 0; index < (await days.count()); index += 1) {
    await days.nth(index).click();
    await expect(slots.first().or(page.getByText('Aucun créneau disponible ce jour-là.'))).toBeVisible();
    if (await slots.first().isVisible()) return slots.first().click();
  }
  throw new Error('Aucun créneau de livraison sur 7 jours');
}

test('un client commande et paie depuis l’app mobile', async ({ page }) => {
  const client = newClient();
  await request('POST', '/auth/api/auth/register', {
    body: { email: client.email, password: client.password, firstName: client.firstName, lastName: client.lastName },
    expected: [200, 201],
  });

  await test.step('connexion', async () => {
    await page.goto('/');
    await page.getByLabel('Adresse e-mail').fill(client.email);
    await page.getByLabel('Mot de passe').fill(client.password);
    await page.getByRole('button', { name: 'Se connecter' }).click();
    await expect(page).toHaveURL(/\/catalogue$/);
  });

  await test.step('carte du restaurant (Catalogue) et panier', async () => {
    await page.getByRole('button', { name: RESTAURANT }).click();
    // Premier plat disponible sans option à choisir
    await page.getByRole('button', { name: /AJOUTER \+$/ }).first().click();
    await expect(page).toHaveURL(/\/product\//);
    // Quantité 3 : au-dessus du minimum de commande du restaurant
    await page.getByText('+', { exact: true }).click();
    await page.getByText('+', { exact: true }).click();
    const added = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().endsWith('/order/v1/cart/items'));
    await page.getByText(/^Ajouter ·/).click();
    expect((await added).ok(), 'ajout au panier').toBe(true);
    await page.getByRole('button', { name: /^Panier, 3 articles/ }).click();
    await page.getByRole('button', { name: /Continuer vers la commande/ }).click();
    await expect(page).toHaveURL(/\/checkout$/);
  });

  await test.step('commande et paiement (prestataire simulé)', async () => {
    await page.getByLabel('Téléphone (format international)').fill(client.phone);
    await page.getByLabel('Adresse', { exact: true }).fill('18 rue de la Folie-Méricourt');
    await page.getByLabel('Code postal').fill('75011');
    await page.getByLabel('Ville').fill('Paris');
    await chooseSlot(page);
    await confirmNextPayment(page, () => page.getByRole('button', { name: /^Commander et payer/ }).click());
    await expect(page).toHaveURL(/\/orders\/[^/]+$/);
  });

  await test.step('suivi de la commande', async () => {
    await expect(page.getByText(/GF-\d{8}-/).first()).toBeVisible();
    await expect(page.getByText(/payée|à préparer|planifiée|confirmée/i).first()).toBeVisible();
  });
});

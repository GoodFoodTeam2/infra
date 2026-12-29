// Back-office (front-admin) : le franchisé prépare une commande payée, l'administrateur voit
// les statistiques et les restaurants, un client n'entre pas.
import { expect, test, type Page } from '@playwright/test';
import { createPaidOrder, eventually, getOrder, newClient, request, seed } from './support';

async function login(page: Page, email: string, password: string) {
  await page.goto('/connexion');
  await page.getByLabel('Adresse e-mail').fill(email);
  await page.getByLabel('Mot de passe').fill(password);
  await page.getByRole('button', { name: 'Se connecter' }).click();
}

test('le franchisé lance puis termine la préparation d’une commande payée', async ({ page }) => {
  const { order, token } = await createPaidOrder();
  const { franchise } = seed.accounts;

  await login(page, franchise.email, franchise.password);
  await expect(page.getByRole('heading', { name: 'Tableau de bord' })).toBeVisible();

  await page.goto('/commandes');
  const card = page.getByLabel(`Commande ${order.orderNumber}`);
  await expect(card).toBeVisible();
  await card.getByRole('button', { name: 'Lancer la préparation' }).click();
  await eventually(() => getOrder(order.id, token), (o) => o.status === 'preparing', 'Préparation lancée');
  await card.getByRole('button', { name: 'Préparation terminée' }).click();
  await eventually(() => getOrder(order.id, token), (o) => o.status === 'completed', 'Commande prête');
});

test('l’administrateur consulte le tableau de bord, les statistiques et les restaurants', async ({ page }) => {
  // Au moins une commande payée : le Reporting a reçu des événements
  await createPaidOrder();
  const { admin } = seed.accounts;

  await login(page, admin.email, admin.password);
  await expect(page.getByRole('heading', { name: 'Tableau de bord' })).toBeVisible();

  await page.goto('/statistiques/commandes');
  await expect(page.getByRole('alert')).toHaveCount(0);
  await page.goto('/restaurants');
  await expect(page.getByText(seed.restaurant.name).first()).toBeVisible();
});

test('un client n’a pas accès au back-office', async ({ page }) => {
  const client = newClient();
  await request('POST', '/auth/api/auth/register', {
    body: { email: client.email, password: client.password, firstName: client.firstName, lastName: client.lastName },
    expected: [200, 201],
  });
  await login(page, client.email, client.password);
  await expect(page.getByText(/accès refusé|réservé|non autorisé/i).first()).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Tableau de bord' })).toHaveCount(0);
});

// App mobile livreur (front-mobile, version web) : une commande payée et préparée (par l'API)
// apparaît dans les courses disponibles ; le livreur la prend, part et la livre. La Commande
// passe « livrée » (événement delivery.delivered via RabbitMQ).
import { expect, test } from '@playwright/test';
import { createPaidOrder, eventually, getDelivery, getOrder, seed, setOrderStatus } from './support';

// Partage de position du livreur pendant la course
test.use({ permissions: ['geolocation'], geolocation: { latitude: 48.8625, longitude: 2.3795 } });

test('un livreur prend en charge une commande prête et la livre', async ({ page }) => {
  const { order, token } = await createPaidOrder();
  await setOrderStatus(order.id, 'preparing');
  await setOrderStatus(order.id, 'completed');
  await eventually(() => getDelivery(order.id, token), (d) => d.status === 'ready', 'Course prête');

  const { courier } = seed.accounts;
  await page.goto('/');
  await page.getByLabel('Adresse e-mail').fill(courier.email);
  await page.getByLabel('Mot de passe').fill(courier.password);
  await page.getByRole('button', { name: 'Se connecter' }).click();
  await expect(page.getByText('Mes courses')).toBeVisible();

  await test.step('prise en charge', async () => {
    await expect(async () => {
      await page.getByRole('button', { name: 'Réessayer' }).click({ timeout: 500 }).catch(() => undefined);
      await page.getByText(order.orderNumber).first().click({ timeout: 3_000 });
      await page.getByText('Prendre en charge').click({ timeout: 3_000 });
    }).toPass({ timeout: 30_000 });
    await eventually(() => getDelivery(order.id, token), (d) => d.status === 'assigned' || Boolean(d.courierId), 'Course réservée');
  });

  await test.step('départ et livraison', async () => {
    page.on('dialog', (dialog) => void dialog.accept());
    // La prise en charge ouvre le détail de la course
    await expect(page.getByText('Prête à récupérer').first()).toBeVisible();
    await page.getByRole('button', { name: 'J’ai récupéré la commande, je pars' }).click();
    await eventually(() => getDelivery(order.id, token), (d) => d.status === 'in_delivery', 'En livraison');
    await page.getByRole('button', { name: 'Commande remise au client' }).click();
    await eventually(() => getDelivery(order.id, token), (d) => d.status === 'delivered', 'Livrée');
    await eventually(() => getOrder(order.id, token), (o) => o.status === 'delivered', 'Commande livrée');
  });
});

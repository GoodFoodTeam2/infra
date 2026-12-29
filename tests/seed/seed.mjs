#!/usr/bin/env node
// Données de test de la stack de release (tests/stack.yml), sur une stack vierge.
//
//   1. Référentiel et carte du Catalogue : seed compilé de l'image catalogue (pays, villes,
//      types de cuisine, 10 restaurants et leurs plats), pour la navigation et la charge.
//   2. Comptes de l'Auth (administrateur, franchisé, livreur) : inscription par l'API, puis
//      rôle attribué en base, comme le décrit le README du dépôt auth.
//   3. Restaurant « GoodFood Release Tests » du franchisé, ouvert tous les jours de 00:00 à
//      23:59 (heure de Paris), avec deux catégories et trois plats : les parcours de commande
//      ne dépendent pas de l'heure du run.
//
// Écrit tests/.state/seed.json (identifiants et comptes) pour Playwright et k6. Tout passe
// par Kong, sauf le seed du Catalogue et l'attribution des rôles (docker compose exec).
// Usage : node tests/seed/seed.mjs (lancé par tests/run.sh).

import { execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { env, kong, mintToken, request } from './lib.mjs';

const TESTS = join(dirname(fileURLToPath(import.meta.url)), '..');

/** Comptes de test, propres à la stack éphémère (mot de passe de test, jamais en prod). */
const PASSWORD = 'Release-Tests-2026!';
const ACCOUNTS = {
  admin: { email: 'admin@release-tests.local', firstName: 'Alex', lastName: 'Admin', role: 'Admin' },
  franchise: { email: 'franchise@release-tests.local', firstName: 'Camille', lastName: 'Franchise', role: 'Franchise' },
  courier: { email: 'livreur@release-tests.local', firstName: 'Lou', lastName: 'Livreur', role: 'Courier' },
};

function compose(args) {
  return execFileSync(
    'docker',
    ['compose', '--env-file', join(TESTS, 'test.env'), '-f', join(TESTS, 'stack.yml'), ...args],
    { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] },
  ).trim();
}

function sql(query) {
  return compose([
    'exec', '-T', 'auth-db', '/opt/mssql-tools18/bin/sqlcmd', '-C', '-I', '-h', '-1', '-W',
    '-S', 'localhost', '-U', 'sa', '-P', env.SQLSERVER_SA_PASSWORD, '-d', 'GoodFoodAuth',
    '-Q', `SET NOCOUNT ON; ${query}`,
  ]);
}

const step = (message) => console.log(`▸ ${message}`);

async function createAccount(key) {
  const account = ACCOUNTS[key];
  await request('POST', '/auth/api/auth/register', {
    body: { email: account.email, password: PASSWORD, firstName: account.firstName, lastName: account.lastName },
    expected: [200, 201],
  });
  const id = sql(`SELECT Id FROM AspNetUsers WHERE NormalizedEmail = UPPER(N'${account.email}');`).toLowerCase();
  if (!/^[0-9a-f-]{36}$/.test(id)) throw new Error(`Compte introuvable : ${account.email}`);
  return { ...account, id, password: PASSWORD };
}

function assignRole(account, restaurantId) {
  sql(`
    DECLARE @UserId uniqueidentifier = '${account.id}';
    DELETE FROM AspNetUserRoles WHERE UserId = @UserId;
    INSERT INTO AspNetUserRoles (UserId, RoleId)
      SELECT @UserId, Id FROM AspNetRoles WHERE NormalizedName = N'${account.role.toUpperCase()}';
    UPDATE AspNetUsers SET RestaurantId = ${restaurantId ? `'${restaurantId}'` : 'NULL'} WHERE Id = @UserId;
  `);
}

async function main() {
  step('Référentiel et carte du Catalogue (seed de l’image catalogue)');
  compose(['exec', '-T', '-e', 'NODE_ENV=staging', 'catalogue', 'node', 'dist/database/seeds/seed.js']);

  step('Comptes de test (Auth)');
  const accounts = {};
  for (const key of Object.keys(ACCOUNTS)) accounts[key] = await createAccount(key);

  const admin = mintToken({ sub: accounts.admin.id, role: 'Admin', email: accounts.admin.email });

  step('Restaurant de test, ouvert toute la journée');
  const { data: cities } = await request('GET', '/catalogue/v1/cities');
  const paris = cities.find((city) => city.name === 'Paris');
  if (!paris) throw new Error('Ville Paris absente du seed du Catalogue');
  const { data: restaurant } = await request('POST', '/catalogue/v1/back-office/restaurants', {
    token: admin,
    body: {
      name: 'GoodFood Release Tests',
      cityId: paris.id,
      ownerUserId: accounts.franchise.id,
      description: 'Restaurant des tests de release (stack éphémère).',
      addressLine1: '10 rue des Tests',
      postalCode: '75011',
      latitude: 48.8625,
      longitude: 2.3795,
      priceRange: 2,
      deliveryFeeCents: 250,
      minimumOrderCents: 0,
      preparationMinutes: 15,
      isActive: true,
      openingHours: [1, 2, 3, 4, 5, 6, 7].map((dayOfWeek) => ({ dayOfWeek, opensAt: '00:00', closesAt: '23:59' })),
    },
  });

  const base = `/catalogue/v1/back-office/restaurants/${restaurant.id}`;
  const category = async (name) => (await request('POST', `${base}/categories`, { token: admin, body: { name } })).data;
  const product = async (categoryId, name, priceCents) =>
    (await request('POST', `${base}/products`, {
      token: admin,
      body: { categoryId, name, priceCents, isAvailable: true, description: `${name} (test)` },
    })).data;
  const mains = await category('Plats');
  const desserts = await category('Desserts');
  const products = [
    await product(mains.id, 'Burger de test', 1290),
    await product(mains.id, 'Salade de test', 990),
    await product(desserts.id, 'Tarte de test', 550),
  ];

  step('Rôles (Auth, en base)');
  for (const key of ['admin', 'courier']) assignRole(accounts[key]);
  assignRole(accounts.franchise, restaurant.id);

  const { data: catalogue } = await request('GET', '/catalogue/v1/restaurants?limit=50');
  const state = {
    kong,
    accounts,
    restaurant: { id: restaurant.id, slug: restaurant.slug, name: restaurant.name },
    products: products.map(({ id, name, priceCents }) => ({ id, name, priceCents })),
    // Restaurants du seed du Catalogue : navigation des tests de charge
    restaurants: catalogue.items.map(({ id, slug }) => ({ id, slug })),
  };
  mkdirSync(join(TESTS, '.state'), { recursive: true });
  writeFileSync(join(TESTS, '.state', 'seed.json'), `${JSON.stringify(state, null, 2)}\n`);
  step(`Terminé : ${state.restaurants.length} restaurants, restaurant de test ${restaurant.slug}`);
}

main().catch((error) => {
  console.error(`✗ ${error.message}`);
  process.exit(1);
});

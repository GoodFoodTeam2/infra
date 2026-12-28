// Tests E2E de release (SCRUM-164), contre la stack éphémère de tests/stack.yml, seedée par
// tests/seed/seed.mjs. Un projet par front, plus les parcours API inter-services.
import { defineConfig, devices } from '@playwright/test';

const port = (name: string, fallback: number) => Number(process.env[name] ?? fallback);
const url = (name: string, fallback: number) => `http://127.0.0.1:${port(name, fallback)}`;

export default defineConfig({
  testDir: './specs',
  // Stack partagée et limites de débit de Kong : un parcours à la fois
  workers: 1,
  fullyParallel: false,
  // Images amd64 émulées en local, runner à 2 cœurs en CI : délais larges
  timeout: 120_000,
  expect: { timeout: 20_000 },
  // Une nouvelle tentative en CI ; un test qui ne passe qu'à la seconde est signalé « flaky »
  retries: process.env.CI ? 1 : 0,
  forbidOnly: Boolean(process.env.CI),
  outputDir: '../.state/e2e-results',
  reporter: [
    ['list'],
    ['html', { outputFolder: '../.state/report/e2e', open: 'never' }],
    ['junit', { outputFile: '../.state/report/e2e-junit.xml' }],
  ],
  use: {
    locale: 'fr-FR',
    timezoneId: 'Europe/Paris',
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
    video: 'retain-on-failure',
    actionTimeout: 20_000,
    navigationTimeout: 45_000,
  },
  projects: [
    { name: 'api', testMatch: /api\.spec\.ts/ },
    { name: 'web-client', testMatch: /web-client\.spec\.ts/, use: { ...devices['Desktop Chrome'], baseURL: url('WEB_PORT', 18080) } },
    { name: 'web-admin', testMatch: /web-admin\.spec\.ts/, use: { ...devices['Desktop Chrome'], baseURL: url('ADMIN_PORT', 18081) } },
    // App mobile en version web, à la taille d'un téléphone
    { name: 'mobile', testMatch: /mobile-.*\.spec\.ts/, use: { ...devices['Pixel 7'], baseURL: url('MOBILE_PORT', 18082) } },
  ],
});

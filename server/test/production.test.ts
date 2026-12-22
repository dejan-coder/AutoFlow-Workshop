import { afterEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { ConfigError, loadConfig } from '../src/config.js';
import { createDb } from '../src/db.js';
import { migrate } from '../src/migrate.js';
import { resetDb } from './helpers.js';

const url = process.env.TEST_DATABASE_URL ?? 'postgres://autoflow:autoflow@localhost:5432/autoflow_test';

describe('konfiguration', () => {
  it('kräver databasadress i drift', () => {
    expect(() => loadConfig({ NODE_ENV: 'production' })).toThrow(ConfigError);
  });

  it('läser Scalingos databasadress och slår på https-skydd i drift', () => {
    const c = loadConfig({ NODE_ENV: 'production', SCALINGO_POSTGRESQL_URL: 'postgres://a:b@db:5432/x', SETUP_TOKEN: 'en-lang-hemlig-kod' });
    expect(c.databaseUrl).toBe('postgres://a:b@db:5432/x');
    expect(c.cookieSecure).toBe(true);
    expect(c.forceHttps).toBe(true);
    expect(c.setupToken).toBe('en-lang-hemlig-kod');
  });

  it('låter DATABASE_URL gå före och går att stänga av https-krav', () => {
    const c = loadConfig({
      NODE_ENV: 'production',
      DATABASE_URL: 'postgres://egen',
      SCALINGO_POSTGRESQL_URL: 'postgres://scalingo',
      FORCE_HTTPS: 'false',
      COOKIE_SECURE: 'false',
    });
    expect(c.databaseUrl).toBe('postgres://egen');
    expect(c.forceHttps).toBe(false);
    expect(c.cookieSecure).toBe(false);
  });

  it('nekar ogiltiga värden', () => {
    expect(() => loadConfig({ DATABASE_SSL: 'kanske' })).toThrow(ConfigError);
    expect(() => loadConfig({ SETUP_TOKEN: 'kort' })).toThrow(ConfigError);
    expect(() => loadConfig({ PORT: 'abc' })).toThrow(ConfigError);
  });

  it('har lokala standardvärden utanför drift', () => {
    const c = loadConfig({});
    expect(c.databaseUrl).toContain('localhost');
    expect(c.cookieSecure).toBe(false);
    expect(c.forceHttps).toBe(false);
  });
});

describe('drift i molnet', () => {
  let cleanup: (() => Promise<void>) | undefined;
  afterEach(async () => {
    await cleanup?.();
    cleanup = undefined;
  });

  async function start(opts: Parameters<typeof buildApp>[1]) {
    const db = createDb(url, { ssl: 'off' });
    await migrate(db);
    await resetDb(db);
    const app = await buildApp(db, opts);
    cleanup = async () => {
      await app.close();
      await db.end();
    };
    return app;
  }

  const admin = { email: 'chef@test.se', name: 'Chef', password: 'hemligt123' };

  it('kräver installationskod för första administratören', async () => {
    const app = await start({ setupToken: 'installationskod-123', requireSetupToken: true });
    const status = await app.inject({ method: 'GET', url: '/api/auth/status' });
    expect(status.json()).toMatchObject({ setup_required: true, setup_token_required: true });

    const none = await app.inject({ method: 'POST', url: '/api/auth/setup', payload: admin });
    expect(none.statusCode).toBe(403);
    const wrong = await app.inject({ method: 'POST', url: '/api/auth/setup', payload: { ...admin, setup_token: 'fel-kod-fel-kod' } });
    expect(wrong.statusCode).toBe(403);
    expect(wrong.json().error).toBe('invalid_setup_token');

    const ok = await app.inject({ method: 'POST', url: '/api/auth/setup', payload: { ...admin, setup_token: 'installationskod-123' } });
    expect(ok.statusCode).toBe(201);
    expect(ok.cookies.find((c) => c.name === 'af_session')).toBeTruthy();
  });

  it('stänger första start i drift om ingen kod är satt', async () => {
    const app = await start({ requireSetupToken: true });
    const res = await app.inject({ method: 'POST', url: '/api/auth/setup', payload: admin });
    expect(res.statusCode).toBe(403);
    expect(res.json().error).toBe('setup_disabled');
  });

  it('sätter säker kaka, https-omdirigering och säkerhetsrubriker', async () => {
    const app = await start({ cookieSecure: true, forceHttps: true });
    const http = await app.inject({ method: 'GET', url: '/api/auth/status', headers: { host: 'verkstad.se', 'x-forwarded-proto': 'http' } });
    expect(http.statusCode).toBe(301);
    expect(http.headers.location).toBe('https://verkstad.se/api/auth/status');

    const res = await app.inject({
      method: 'POST',
      url: '/api/auth/setup',
      payload: admin,
      headers: { 'x-forwarded-proto': 'https' },
    });
    expect(res.statusCode).toBe(201);
    expect(res.cookies.find((c) => c.name === 'af_session')?.secure).toBe(true);
    expect(res.headers['strict-transport-security']).toContain('max-age');
    expect(res.headers['x-content-type-options']).toBe('nosniff');
    expect(res.headers['cache-control']).toBe('no-store');
  });

  it('hälsokontrollen svarar över http och kontrollerar databasen', async () => {
    const app = await start({ forceHttps: true });
    const res = await app.inject({ method: 'GET', url: '/health', headers: { 'x-forwarded-proto': 'http' } });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ status: 'ok', database: 'ok' });
  });

  it('hälsokontrollen svarar 503 när databasen inte går att nå', async () => {
    const db = createDb('postgres://autoflow:autoflow@127.0.0.1:1/finns_inte', { ssl: 'off' });
    const app = await buildApp(db);
    cleanup = async () => {
      await app.close();
      await db.end();
    };
    const res = await app.inject({ method: 'GET', url: '/health' });
    expect(res.statusCode).toBe(503);
  });

  it('migreringar kan köras samtidigt utan att krocka', async () => {
    const db = createDb(url, { ssl: 'off' });
    cleanup = () => db.end();
    const results = await Promise.all([migrate(db), migrate(db)]);
    expect(results.flat()).toEqual([]);
  });

  it('reservläge: går att logga in och läsa men inte ändra', async () => {
    const app = await start({});
    await app.inject({ method: 'POST', url: '/api/auth/setup', payload: admin });
    const standby = await buildApp(app.db, { standby: true });

    const login = await standby.inject({ method: 'POST', url: '/api/auth/login', payload: { email: admin.email, password: admin.password } });
    expect(login.statusCode).toBe(200);
    const cookies = { af_session: login.cookies.find((c) => c.name === 'af_session')!.value };

    expect((await standby.inject({ method: 'GET', url: '/api/customers', cookies })).statusCode).toBe(200);
    for (const [method, url] of [['POST', '/api/customers'], ['POST', '/api/invoices'], ['PATCH', '/api/customers/1'], ['DELETE', '/api/customers/1'], ['POST', '/api/auth/password']] as const) {
      const res = await standby.inject({ method, url, cookies, payload: {} });
      expect(res.statusCode).toBe(403);
      expect(res.json().error).toBe('standby_read_only');
    }
    const status = await standby.inject({ method: 'GET', url: '/api/auth/status', cookies });
    expect(status.json()).toMatchObject({ setup_required: false, standby: { copied_at: null }, user: { email: admin.email } });
    expect((await app.inject({ method: 'GET', url: '/api/auth/status' })).json()).not.toHaveProperty('standby');
    await standby.close();
  });

  it('reservläge utan kopia öppnar inte för att skapa en administratör', async () => {
    const app = await start({ standby: true });
    expect((await app.inject({ method: 'GET', url: '/api/auth/status' })).json()).toMatchObject({ setup_required: false });
    expect((await app.inject({ method: 'POST', url: '/api/auth/setup', payload: admin })).statusCode).toBe(403);
  });
});

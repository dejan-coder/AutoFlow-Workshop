import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildApp } from './app.js';
import { config } from './config.js';
import { createDb } from './db.js';
import { migrate } from './migrate.js';
import { smsProviderFromEnv } from './modules/messages/sms.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const db = createDb(config.databaseUrl, { ssl: config.databaseSsl, caCert: config.databaseCaCert, max: config.databasePoolMax });

const applied = await migrate(db);
if (applied.length) console.log(`Databasen uppdaterad: ${applied.join(', ')}`);

const app = await buildApp(db, {
  logger: true,
  webDir: process.env.WEB_DIR ?? path.resolve(here, '../../web/dist'),
  smsProvider: smsProviderFromEnv(),
  cookieSecure: config.cookieSecure,
  forceHttps: config.forceHttps,
  setupToken: config.setupToken,
  requireSetupToken: config.production,
  standby: config.standby,
});

if (config.production && !config.setupToken && !config.standby) {
  app.log.warn('SETUP_TOKEN är inte satt. Om databasen saknar användare går det inte att skapa administratören förrän den sätts.');
}

// Molnleverantören skickar SIGTERM vid omstart och ny version: avsluta pågående anrop och stäng databasen snyggt
let closing = false;
for (const signal of ['SIGTERM', 'SIGINT'] as const) {
  process.on(signal, async () => {
    if (closing) return;
    closing = true;
    app.log.info(`${signal} mottaget, stänger ner`);
    const timer = setTimeout(() => process.exit(1), 10_000);
    try {
      await app.close();
      await db.end();
    } finally {
      clearTimeout(timer);
      process.exit(0);
    }
  });
}

await app.listen({ port: config.port, host: '0.0.0.0' });

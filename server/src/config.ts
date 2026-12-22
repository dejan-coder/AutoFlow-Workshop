/**
 * All konfiguration läses från miljövariabler här, så att samma kod kan köras lokalt och i molnet.
 * Hemligheter (lösenord, API-nycklar) ska aldrig skrivas i koden eller i git, bara sättas som miljövariabler
 * hos molnleverantören. Se server/.env.example.
 */
export type DbSsl = 'auto' | 'off' | 'on' | 'no-verify';

export interface Config {
  production: boolean;
  databaseUrl: string;
  /** Hur anslutningen till databasen krypteras. 'auto' = som databasadressen anger (sslmode=...). */
  databaseSsl: DbSsl;
  /** Valfritt CA-certifikat (PEM) för att verifiera databasens certifikat. */
  databaseCaCert?: string;
  databasePoolMax: number;
  port: number;
  cookieSecure: boolean;
  /** Skicka besökare som kommer via http vidare till https. */
  forceHttps: boolean;
  /** Engångskod som krävs för att skapa den första administratören. */
  setupToken?: string;
  /** Reservläge: programmet visar en kopia av serverns data och går bara att läsa i. */
  standby: boolean;
}

const bool = (v: string | undefined, fallback: boolean) => {
  if (v === undefined || v === '') return fallback;
  return ['1', 'true', 'yes', 'ja', 'on'].includes(v.trim().toLowerCase());
};

export class ConfigError extends Error {}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const production = env.NODE_ENV === 'production';
  // Scalingo m.fl. lägger databasadressen i en egen variabel. DATABASE_URL vinner om båda finns.
  const databaseUrl = env.DATABASE_URL || env.SCALINGO_POSTGRESQL_URL || (production ? '' : 'postgres://autoflow:autoflow@localhost:5432/autoflow');
  if (!databaseUrl) {
    throw new ConfigError('DATABASE_URL saknas. Sätt databasens adress som miljövariabel.');
  }

  const sslRaw = (env.DATABASE_SSL ?? 'auto').trim().toLowerCase();
  const sslMap: Record<string, DbSsl> = { auto: 'auto', '': 'auto', off: 'off', false: 'off', on: 'on', true: 'on', 'no-verify': 'no-verify' };
  const databaseSsl = sslMap[sslRaw];
  if (!databaseSsl) throw new ConfigError(`DATABASE_SSL måste vara auto, on, off eller no-verify (fick "${env.DATABASE_SSL}")`);

  const port = Number(env.PORT ?? 3000);
  if (!Number.isInteger(port) || port <= 0) throw new ConfigError(`PORT är ogiltig: "${env.PORT}"`);

  const setupToken = env.SETUP_TOKEN?.trim() || undefined;
  if (setupToken && setupToken.length < 12) {
    throw new ConfigError('SETUP_TOKEN ska vara minst 12 tecken lång.');
  }

  return {
    production,
    databaseUrl,
    databaseSsl,
    databaseCaCert: env.DATABASE_CA_CERT?.replace(/\\n/g, '\n') || undefined,
    databasePoolMax: Number(env.DATABASE_POOL_MAX ?? 10) || 10,
    port,
    // I drift körs programmet alltid bakom https, så kakan ska bara skickas krypterat
    cookieSecure: bool(env.COOKIE_SECURE, production),
    forceHttps: bool(env.FORCE_HTTPS, production),
    setupToken,
    standby: bool(env.STANDBY, false),
  };
}

export const config = loadConfig();

import pg from 'pg';
import type { DbSsl } from './config.js';

// BIGINT och NUMERIC -> number (belopp har två decimaler och ryms gott i JS number)
pg.types.setTypeParser(20, (v) => Number(v));
pg.types.setTypeParser(1700, (v) => Number(v));
// DATE -> 'ÅÅÅÅ-MM-DD' som sträng, utan tidszonsomvandling
pg.types.setTypeParser(1082, (v) => v);

export type Db = pg.Pool;
/** Något som kan köra frågor: poolen eller en klient i en transaktion. */
export type Q = Pick<pg.PoolClient, 'query'>;

export interface DbOptions {
  ssl?: DbSsl;
  caCert?: string;
  max?: number;
}

/**
 * Skapar anslutningspoolen. Med ssl satt till något annat än 'auto' tas sslmode bort ur adressen,
 * eftersom node-postgres annars låter adressen gå före inställningen.
 */
export function createDb(connectionString: string, opts: DbOptions = {}): Db {
  const ssl = opts.ssl ?? 'auto';
  let url = connectionString;
  let sslOption: pg.PoolConfig['ssl'];
  if (ssl !== 'auto') {
    const u = new URL(connectionString);
    for (const k of ['sslmode', 'ssl', 'sslcert', 'sslkey', 'sslrootcert', 'uselibpqcompat']) u.searchParams.delete(k);
    url = u.toString();
    if (ssl === 'on') sslOption = opts.caCert ? { ca: opts.caCert, rejectUnauthorized: true } : { rejectUnauthorized: true };
    else if (ssl === 'no-verify') sslOption = { rejectUnauthorized: false };
    else sslOption = false;
  }
  const pool = new pg.Pool({
    connectionString: url,
    ssl: sslOption,
    max: opts.max ?? 10,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 10_000,
  });
  // Ett tappat anslutningsfel på en vilande klient ska inte krascha hela servern
  pool.on('error', (err) => console.error('Databasanslutningen avbröts:', err.message));
  return pool;
}

export async function withTx<T>(db: Db, fn: (client: pg.PoolClient) => Promise<T>): Promise<T> {
  const client = await db.connect();
  try {
    await client.query('BEGIN');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }
}

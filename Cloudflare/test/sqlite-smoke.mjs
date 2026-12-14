import { readdirSync, readFileSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { D1IdentityRepository } from "../src/identity-repository.js";

/** Local-only syntax/semantics smoke adapter. This is not D1 and makes no
 * claim about Cloudflare batch isolation, contention or production behavior. */
export class SQLiteD1Adapter {
  constructor(db) { this.db = db; }
  prepare(sql) {
    const db = this.db;
    return {
      bind(...values) {
        const statement = db.prepare(sql);
        const normalized = values.map((value) => value === undefined ? null : value);
        return {
          async first() { return statement.get(...normalized) || null; },
          async all() { return { results: statement.all(...normalized) }; },
          async run() {
            const result = statement.run(...normalized);
            return { meta: { changes: Number(result.changes) } };
          },
        };
      },
    };
  }
  async batch(statements) {
    this.db.exec("BEGIN");
    try {
      const results = [];
      for (const statement of statements) results.push(await statement.run());
      this.db.exec("COMMIT");
      return results;
    } catch (error) {
      this.db.exec("ROLLBACK");
      throw error;
    }
  }
}

export function createSQLiteRepository() {
  const db = new DatabaseSync(":memory:");
  db.exec("PRAGMA foreign_keys = ON");
  const migrationDirectory = new URL("../migrations/", import.meta.url);
  const migrations = readdirSync(migrationDirectory)
    .filter((name) => /^\d+.*\.sql$/.test(name))
    .sort();
  for (const name of migrations) {
    db.exec(readFileSync(new URL(name, migrationDirectory), "utf8"));
  }
  return { db, repository: new D1IdentityRepository(new SQLiteD1Adapter(db)) };
}

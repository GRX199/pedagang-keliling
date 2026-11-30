import { readFile } from 'node:fs/promises'
import { parse } from 'pgsql-parser'

const migrationFiles = [
  'supabase/schema.sql',
  'supabase/phase1-foundation.sql',
  'supabase/admin-foundation.sql',
  'supabase/production-hardening.sql',
  'supabase/order-payment-guard.sql',
  'supabase/pickup-flow.sql',
  'supabase/pickup-simple-handover.sql',
  'supabase/pickup-cod-progress.sql',
  'supabase/pickup-service-limits.sql',
  'supabase/pickup-verification.sql',
]

for (const file of migrationFiles) {
  const sql = await readFile(new URL(`../${file}`, import.meta.url), 'utf8')
  await parse(sql)
  console.log(`SQL valid: ${file}`)
}

# Troubleshooting

Common things that break and how to fix them.

## n8n won't start / falls over after reboot

If you're using PM2 on Windows and n8n keeps dying:

```powershell
D:\nodejs-global\pm2.cmd list
```

If status shows `errored` or process is missing, check logs:

```powershell
D:\nodejs-global\pm2.cmd logs n8n --lines 50
```

The most common errors:

**`SyntaxError: Invalid or unexpected token` with @ECHO off**
- Cause: PM2 is trying to interpret `n8n.cmd` as JavaScript
- Fix: start with the JS entry point directly:
  ```powershell
  pm2 delete n8n
  $env:N8N_USER_FOLDER = "D:\n8n-data"
  pm2 start "D:\nodejs-global\node_modules\n8n\bin\n8n" --name n8n --interpreter node
  pm2 save
  ```

**n8n shows empty workspace / no workflows**
- Cause: started without `N8N_USER_FOLDER` env var, so n8n created a fresh DB at `~/.n8n` instead of using your real one
- Fix: stop n8n, set the env var, restart (see fix above)

## DeepSeek calls fail

**HTTP 401 Unauthorized:**
- Check the API key is correct and has balance (deepseek.com → Account → Top up)
- Free tier has $0 credit; need to add at least $2 to use the API

**HTTP 429 Rate limit:**
- DeepSeek's free tier is generous but not infinite. Wait 60 seconds and retry.
- For production, the system retries with exponential backoff automatically

**Response is malformed JSON:**
- DeepSeek occasionally returns text outside the JSON when not given strict instructions
- Check that your prompt includes `response_format: {"type": "json_object"}` and instructs the model to "respond ONLY with JSON"

## Gmail OAuth keeps disconnecting

- Google revokes OAuth tokens after 90 days of inactivity for unverified apps
- Fix: make your Google Cloud Project app status "In production" (requires verification, can take 1-2 weeks for new domains) OR re-authorize manually every 60 days

For dev/test, just re-auth via n8n credentials UI when it breaks.

## Telegram bot doesn't reply

Three layers to check:

1. **Bot token correct?** — Test with curl: `curl https://api.telegram.org/bot{TOKEN}/getMe` should return your bot info.

2. **Webhook configured?** — n8n's Telegram trigger uses long polling by default, so this is rarely an issue. If you switched to webhook mode, verify with `curl https://api.telegram.org/bot{TOKEN}/getWebhookInfo`.

3. **Allowed chat IDs?** — Workflow 7 has a Code node that checks `msg.chat.id` against `allowed_chat_ids`. Get your chat ID by messaging [@userinfobot](https://t.me/userinfobot) and add it to the Code node.

## Reply classifier marks everything as "spam" or "auto_reply"

This usually means the prompt isn't getting enough context. Check:

- The conversation node passes the FULL email body, not just subject
- The DeepSeek call has the example outputs (few-shot examples) — without them, the model defaults to "auto_reply" for short messages
- Confidence threshold: if every reply is below 0.7, the prompt's examples don't match real-world patterns. Add 2-3 of your actual customer reply examples as few-shot.

## Postgres connection drops

**`SSL connection has been closed unexpectedly`:**
- Supabase free tier puts projects in pause mode after 7 days of no activity
- Open Supabase dashboard, click "Resume project", retry

**Connection pool exhausted:**
- n8n's default Postgres node opens a new connection per execution. With many concurrent workflows, you can exhaust Supabase's free tier (60 connections)
- Fix: set `ssl_min_protocol_version=TLSv1.2` and use connection pooling via Supabase's pgBouncer (port 6543 instead of 5432)

## Drafts pile up but never send

If `outreach_log.status` rows accumulate as `awaiting_approval` and never become `sent`:

- The `/approve` Telegram command isn't reaching Workflow 7's command handler
- Check Workflow 7 is active (toggle in top-right is green)
- Check the chat ID restriction — your messages might be silently ignored

Quick fix: temporarily comment out the chat_id check in Workflow 7's Code node, send `/approve <id>`, see if it works. If yes, the chat_id whitelist needs your ID added.

## Cron triggers don't fire

n8n cron triggers depend on the n8n process being running at the scheduled time. If n8n was down at 09:00 and started at 10:00, the daily 09:00 cron will NOT backfill — it'll fire next day.

For mission-critical scheduling, use external cron (Windows Task Scheduler, systemd timer) that hits an n8n webhook URL. n8n's webhook trigger is more reliable than its scheduler.

## Workflow execution is very slow

Check execution time per node in n8n's execution history. Common culprits:

- **Long-running HTTP requests:** add timeout to scrape nodes (default is no timeout, can hang forever)
- **Big batches of LLM calls in serial:** loop over items in parallel via SplitInBatches with batch_size > 1
- **Postgres queries without indexes:** the schema.sql includes the basic indexes, but if you added columns and queries that aren't covered, add an index

Check Postgres slow queries:

```sql
SELECT query, calls, total_exec_time
FROM pg_stat_statements
WHERE total_exec_time > 1000
ORDER BY total_exec_time DESC
LIMIT 20;
```

## I deleted a workflow by mistake

n8n keeps deleted workflows for 30 days in Workflows → ⋮ → Show Deleted. Restore from there.

If you skipped that and they're really gone, the workflow JSON is in this repo — re-import.

## My data is wrong / corrupted

Roll back to a backup. If you didn't set up backups, the next-best option:

```sql
-- See what changed in the last hour
SELECT * FROM leads WHERE last_touched_at > NOW() - INTERVAL '1 hour' ORDER BY last_touched_at DESC;

-- Manually fix or delete bad rows
UPDATE leads SET status = 'discovered' WHERE id = 1234;
```

For Premium-tier customers, I run automated daily backups + 30-day retention as part of the hosted-on-our-VPS option ($200-300/mo).

## Where to ask for help

Open an issue on this GitHub repo with:
1. What you tried
2. The exact error message
3. The n8n version you're running (`pm2 logs n8n` shows it on startup)
4. The workflow that's failing

Don't paste credentials. Ever.

Or DM me on Fiverr (@alexkinis) for paid debugging support — typically $30-50 for an issue that's not a config problem.

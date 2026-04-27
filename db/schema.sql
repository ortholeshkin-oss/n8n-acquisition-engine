-- AI Acquisition Engine — Postgres schema
-- Compatible with: Supabase free tier, vanilla Postgres 14+, n8n's built-in Postgres
--
-- One database, six tables, designed so the eight workflows can read/write
-- without stepping on each other's toes. Status fields drive the state
-- machine that pulls a lead through the funnel.

-- =====================================================================
-- 1. LEADS — the master record per company
-- =====================================================================

CREATE TABLE IF NOT EXISTS leads (
    id              BIGSERIAL PRIMARY KEY,
    company_url     TEXT NOT NULL UNIQUE,
    company_name    TEXT,
    one_liner       TEXT,
    industry        TEXT,
    employee_size   TEXT,
    funding_stage   TEXT,
    main_product    TEXT,
    buyer_persona   TEXT,
    fit_score       SMALLINT CHECK (fit_score BETWEEN 0 AND 10),
    pitch_angle     TEXT,
    contact_emails  JSONB DEFAULT '[]'::jsonb,
    key_signals     JSONB DEFAULT '[]'::jsonb,

    -- pipeline state
    status          TEXT NOT NULL DEFAULT 'discovered'
                    CHECK (status IN (
                        'discovered',     -- WF1 wrote it
                        'enriching',      -- WF2 is working
                        'enriched',       -- WF2 done, ready for WF3
                        'personalizing',  -- WF3 is working
                        'personalized',   -- WF3 done, ready for WF4
                        'sent',           -- WF4 sent draft
                        'replied',        -- inbound reply matched (WF5)
                        'booked',         -- WF6 finalized meeting
                        'paused',         -- owner paused via /pause
                        'rejected',       -- not_interested or wrong_person
                        'failed'          -- too many errors, parked
                    )),

    -- bookkeeping
    discovered_at   TIMESTAMPTZ DEFAULT NOW(),
    enriched_at     TIMESTAMPTZ,
    last_touched_at TIMESTAMPTZ DEFAULT NOW(),
    error_count     SMALLINT DEFAULT 0,
    notes           TEXT
);

CREATE INDEX IF NOT EXISTS idx_leads_status ON leads(status);
CREATE INDEX IF NOT EXISTS idx_leads_fit_score ON leads(fit_score DESC) WHERE status = 'enriched';
CREATE INDEX IF NOT EXISTS idx_leads_last_touched ON leads(last_touched_at DESC);


-- =====================================================================
-- 2. OUTREACH_SEQUENCES — the 4 messages drafted per lead
-- =====================================================================

CREATE TABLE IF NOT EXISTS outreach_sequences (
    id              BIGSERIAL PRIMARY KEY,
    lead_id         BIGINT NOT NULL REFERENCES leads(id) ON DELETE CASCADE,

    -- 4 messages per sequence
    email_1_subject TEXT,
    email_1_body    TEXT,
    linkedin_dm     TEXT,
    email_2_subject TEXT,        -- day-4 follow-up
    email_2_body    TEXT,
    email_3_subject TEXT,        -- day-8 break-up
    email_3_body    TEXT,

    generated_at    TIMESTAMPTZ DEFAULT NOW(),
    model_used      TEXT DEFAULT 'deepseek-chat',
    tokens_used     INTEGER,

    UNIQUE(lead_id)              -- one sequence per lead
);

CREATE INDEX IF NOT EXISTS idx_sequences_lead ON outreach_sequences(lead_id);


-- =====================================================================
-- 3. OUTREACH_LOG — every send attempt across channels
-- =====================================================================

CREATE TABLE IF NOT EXISTS outreach_log (
    id              BIGSERIAL PRIMARY KEY,
    lead_id         BIGINT NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    sequence_id     BIGINT REFERENCES outreach_sequences(id) ON DELETE SET NULL,

    channel         TEXT NOT NULL CHECK (channel IN ('email', 'linkedin', 'twitter')),
    step            SMALLINT NOT NULL,            -- 1 = initial, 2 = follow-up, 3 = break-up
    status          TEXT NOT NULL CHECK (status IN (
                        'queued',                  -- WF4 wrote draft, waiting for approval
                        'awaiting_approval',       -- pinged via Telegram, owner needs to /approve
                        'approved',                -- owner approved, ready to fire
                        'sent',                    -- actually delivered
                        'bounced',                 -- email bounced
                        'paused',                  -- owner paused
                        'skipped'                  -- email failed MX check, skipped
                    )),

    sent_to         TEXT,                          -- email address or LinkedIn URL
    gmail_draft_id  TEXT,                          -- ID of the Gmail draft when channel='email'
    gmail_msg_id    TEXT,                          -- after actually sent

    queued_at       TIMESTAMPTZ DEFAULT NOW(),
    sent_at         TIMESTAMPTZ,
    error_message   TEXT
);

CREATE INDEX IF NOT EXISTS idx_log_lead ON outreach_log(lead_id);
CREATE INDEX IF NOT EXISTS idx_log_status ON outreach_log(status);
CREATE INDEX IF NOT EXISTS idx_log_channel_status ON outreach_log(channel, status);


-- =====================================================================
-- 4. CONVERSATIONS — inbound replies, classified
-- =====================================================================

CREATE TABLE IF NOT EXISTS conversations (
    id              BIGSERIAL PRIMARY KEY,
    lead_id         BIGINT REFERENCES leads(id) ON DELETE SET NULL,
    outreach_log_id BIGINT REFERENCES outreach_log(id) ON DELETE SET NULL,

    -- inbound message
    from_email      TEXT NOT NULL,
    subject         TEXT,
    body_text       TEXT NOT NULL,
    received_at     TIMESTAMPTZ DEFAULT NOW(),
    gmail_msg_id    TEXT UNIQUE,

    -- classifier output
    classification  TEXT NOT NULL CHECK (classification IN (
                        'interested',
                        'objection',
                        'not_interested',
                        'out_of_office',
                        'spam',
                        'auto_reply',
                        'wrong_person',
                        'unclassified'
                    )),
    confidence      NUMERIC(3,2) CHECK (confidence BETWEEN 0 AND 1),

    -- structured extraction
    objection_type  TEXT,                          -- pricing | timing | authority | need
    availability    JSONB,                         -- detected meeting hints
    referral        TEXT,                          -- if wrong_person, who they pointed to
    return_date     DATE,                          -- if out_of_office, when they're back
    summary         TEXT,                          -- 1-line summary for Slack ping

    -- handoff state
    notified_owner  BOOLEAN DEFAULT FALSE,
    handled_at      TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_conv_lead ON conversations(lead_id);
CREATE INDEX IF NOT EXISTS idx_conv_class ON conversations(classification);
CREATE INDEX IF NOT EXISTS idx_conv_unhandled ON conversations(handled_at) WHERE handled_at IS NULL;


-- =====================================================================
-- 5. MEETINGS — booked calls
-- =====================================================================

CREATE TABLE IF NOT EXISTS meetings (
    id              BIGSERIAL PRIMARY KEY,
    lead_id         BIGINT NOT NULL REFERENCES leads(id) ON DELETE CASCADE,
    conversation_id BIGINT REFERENCES conversations(id) ON DELETE SET NULL,

    proposed_slots  JSONB NOT NULL,                -- [{start, end, tz}, ...]
    chosen_slot     JSONB,                         -- which one prospect picked
    cal_event_id    TEXT,                          -- Cal.com / Google Calendar ID
    meeting_url     TEXT,                          -- Zoom / Meet / Cal.com link

    status          TEXT NOT NULL DEFAULT 'proposed'
                    CHECK (status IN (
                        'proposed',                 -- 3 slots offered
                        'awaiting_approval',        -- owner needs to approve draft reply
                        'sent',                     -- reply sent with Cal link
                        'booked',                   -- prospect picked a slot
                        'completed',                -- meeting happened
                        'no_show',                  -- prospect didn't show
                        'cancelled'                 -- either side cancelled
                    )),

    proposed_at     TIMESTAMPTZ DEFAULT NOW(),
    booked_at       TIMESTAMPTZ,
    completed_at    TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_meetings_lead ON meetings(lead_id);
CREATE INDEX IF NOT EXISTS idx_meetings_status ON meetings(status);


-- =====================================================================
-- 6. ANALYTICS_SNAPSHOTS — weekly aggregates from WF8
-- =====================================================================

CREATE TABLE IF NOT EXISTS analytics_snapshots (
    id              BIGSERIAL PRIMARY KEY,
    week_starting   DATE NOT NULL UNIQUE,

    leads_discovered    INTEGER DEFAULT 0,
    leads_enriched      INTEGER DEFAULT 0,
    sequences_drafted   INTEGER DEFAULT 0,
    emails_sent         INTEGER DEFAULT 0,
    replies_received    INTEGER DEFAULT 0,
    interested_count    INTEGER DEFAULT 0,
    objection_count     INTEGER DEFAULT 0,
    booked_count        INTEGER DEFAULT 0,

    top_industries      JSONB,                     -- [{industry, reply_rate}, ...]
    top_pitch_angles    JSONB,                     -- which pitch_angle phrasing won
    deepseek_cost_usd   NUMERIC(10,4) DEFAULT 0,

    summary_text        TEXT,                      -- LLM-generated executive summary
    recommendations     TEXT,                      -- LLM-generated next-week suggestions
    pdf_url             TEXT,                      -- S3/local path to generated PDF

    generated_at        TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_analytics_week ON analytics_snapshots(week_starting DESC);


-- =====================================================================
-- 7. OWNER_PREFERENCES — Telegram bot memory (optional but recommended)
-- =====================================================================

CREATE TABLE IF NOT EXISTS owner_preferences (
    id              BIGSERIAL PRIMARY KEY,
    key             TEXT NOT NULL UNIQUE,          -- e.g. 'min_employee_size', 'excluded_industries'
    value           JSONB NOT NULL,
    updated_at      TIMESTAMPTZ DEFAULT NOW()
);

-- Bootstrapping defaults (run once on setup)
INSERT INTO owner_preferences (key, value) VALUES
    ('min_employee_size',       '50'::jsonb),
    ('min_fit_score',           '7'::jsonb),
    ('daily_email_limit',       '20'::jsonb),
    ('excluded_industries',     '[]'::jsonb),
    ('preferred_timezone',      '"Europe/Prague"'::jsonb)
ON CONFLICT (key) DO NOTHING;


-- =====================================================================
-- VIEWS — for the Telegram bot and analytics queries
-- =====================================================================

-- Hot leads ready for outreach approval
CREATE OR REPLACE VIEW v_hot_leads AS
SELECT
    l.id,
    l.company_name,
    l.industry,
    l.fit_score,
    l.pitch_angle,
    s.email_1_subject,
    s.email_1_body
FROM leads l
JOIN outreach_sequences s ON s.lead_id = l.id
WHERE l.status = 'personalized'
  AND l.fit_score >= 7
ORDER BY l.fit_score DESC, l.last_touched_at ASC
LIMIT 50;

-- Funnel snapshot for /stats command
CREATE OR REPLACE VIEW v_funnel_snapshot AS
SELECT
    (SELECT COUNT(*) FROM leads WHERE discovered_at > NOW() - INTERVAL '7 days') AS leads_this_week,
    (SELECT COUNT(*) FROM outreach_log WHERE status = 'sent' AND sent_at > NOW() - INTERVAL '7 days') AS sent_this_week,
    (SELECT COUNT(*) FROM conversations WHERE received_at > NOW() - INTERVAL '7 days') AS replies_this_week,
    (SELECT COUNT(*) FROM conversations WHERE classification = 'interested' AND received_at > NOW() - INTERVAL '7 days') AS interested_this_week,
    (SELECT COUNT(*) FROM meetings WHERE booked_at > NOW() - INTERVAL '7 days') AS booked_this_week;


-- =====================================================================
-- DONE
-- =====================================================================
-- Apply with:
--   psql -h <supabase-host> -U postgres -d postgres -f schema.sql
-- Or paste into Supabase SQL Editor and Run.

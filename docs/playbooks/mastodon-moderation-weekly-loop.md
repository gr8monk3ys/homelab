# Mastodon Moderation + Weekly Ops Playbook

This is the operating playbook for `social.lscaturchio.xyz`.

## Goal
- Keep the instance safe from spam and abuse.
- Keep sign-up friction low for real humans.
- Maintain momentum with consistent posting and replies.

## Daily (5-10 min)
1. Review pending approvals: `/admin/accounts?status=pending`.
2. Approve clear humans quickly.
3. Deny obvious spam and bot farms.
4. Check reports queue: `/admin/reports`.

## Weekly (20-30 min)
1. Read the weekly ops report notification.
2. Execute the action checklist in priority order.
3. Review this week's generated draft pack in `mastodon/drafts/*-drafts.md`.
4. If auto-schedule is disabled, schedule at least 3 public posts.
5. If auto-schedule is enabled, verify the scheduled queue and edit any weak drafts.
6. Reply/boost quality posts from local users.
7. Review backup and offsite backup freshness.

Helpful commands:
- Generate drafts now: `./scripts/monitor/mastodon_weekly_post_drafts.sh`
- Schedule reviewed drafts manually: `./scripts/apps/mastodon_schedule_drafts.sh --file mastodon/drafts/<week>-drafts.json --indices 1,2,3`
- Toggle auto-schedule: set `MASTODON_WEEKLY_DRAFTS_AUTOSCHEDULE=true|false` in `.env`

## Approval Criteria (approve fast)
Approve when at least 2 of these are true:
- Bio is coherent and specific.
- Username/display name looks human.
- Signup reason is specific and aligned with instance culture.
- Profile has some external presence (site/GitHub/LinkedIn/other social).
- No obvious spam patterns in profile text.

## Deny Criteria (block fast)
Deny when any are true:
- Crypto/airdrop/scam language.
- Generic SEO/marketing spam copy.
- Mass-generated usernames plus empty profile.
- Reused suspicious links/domains.
- Hate/harassment/extremist indicators.

## Canned Responses
### Approval
"Approved. Welcome to Lorenzo Social. Please post an #introduction and check community guidelines."

### Request More Info
"Thanks for signing up. Please share a bit more about what you want to discuss here and we will review again."

### Denial
"Signup denied due to spam-risk indicators. If this is a mistake, reply with context and we can review manually."

## Guardrail Modes
- Baseline (lower friction):
  - `./scripts/apps/mastodon_antispam_guardrails.sh --mode baseline`
- Elevated (spam wave):
  - `./scripts/apps/mastodon_antispam_guardrails.sh --mode elevated`

## Incident Escalation
Move to elevated mode immediately when any trigger fires:
- More than 5 spam signups in 24h.
- Repeated abuse reports from new users.
- Moderation queue cannot be cleared within a day.

When stable for 7 days, revert to baseline mode.

## Ownership
- Primary operator: `@gr8monk3ys`
- Contact email: `lorenzosca7@protonmail.ch`

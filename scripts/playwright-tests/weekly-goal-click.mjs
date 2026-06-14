// Playwright test: verify clicking a weekly goal card opens the edit as a FULL PAGE
// (not a modal overlay) on BOTH the Today page and the Plan page.
//
// Run: node weekly-goal-click.mjs
// Outputs: /tmp/intentional-pw/<step>.png + console.log

import { chromium } from 'playwright';
import { mkdirSync, writeFileSync } from 'fs';
import { resolve } from 'path';

const OUT = '/tmp/intentional-pw';
mkdirSync(OUT, { recursive: true });

const APP = 'file://' + resolve(process.cwd(), '../../docs/unified-design-2026-05-13/app.html');

const browser = await chromium.launch({ headless: true });
const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
const page = await ctx.newPage();

const logs = [];
page.on('console', m => logs.push(`[${m.type()}] ${m.text()}`));
page.on('pageerror', e => logs.push(`[pageerror] ${e.message}`));

await page.goto(APP);
await page.waitForLoadState('domcontentloaded');
await page.waitForTimeout(800);

let passed = 0, failed = 0;
function assert(cond, msg) {
  if (cond) { logs.push(`  ✓ ${msg}`); passed++; }
  else { logs.push(`  ✗ ${msg}`); failed++; }
}

async function assertFullPage(label) {
  // The goal-edit view should be VISIBLE
  const viewVisible = await page.locator('#view-goal-edit').evaluate(el => !el.hidden);
  assert(viewVisible, `${label}: view-goal-edit is visible`);

  // The .ge-page container should exist
  const pageEl = await page.locator('.ge-page').count();
  assert(pageEl === 1, `${label}: .ge-page rendered`);

  // The modal overlay must be HIDDEN (not a popup)
  const modalHidden = await page.locator('#modal-overlay').evaluate(el => el.hidden);
  assert(modalHidden, `${label}: modal-overlay is hidden (not a popup)`);

  // The other view containers should be HIDDEN
  const todayHidden = await page.locator('#view-today').evaluate(el => el.hidden);
  assert(todayHidden, `${label}: view-today is hidden during edit`);
  const planHidden = await page.locator('#view-plan').evaluate(el => el.hidden);
  assert(planHidden, `${label}: view-plan is hidden during edit`);

  // Sidebar should still be visible
  const sidebarVisible = await page.locator('aside').isVisible().catch(() => false);
  assert(sidebarVisible, `${label}: sidebar still visible (full-page layout)`);
}

// ========== TODAY → click card → full page ==========
logs.push('\n=== FROM TODAY ===');
await page.screenshot({ path: `${OUT}/01-today-initial.png` });

const todayCards = await page.locator('.wg-card').count();
assert(todayCards === 3, `Today has 3 wg-cards (got ${todayCards})`);

await page.locator('.wg-card').first().locator('.wg-ttl').click();
await page.waitForTimeout(400);
await page.screenshot({ path: `${OUT}/02-from-today-edit.png` });

await assertFullPage('Today→Edit');

const titleVal = await page.locator('#ge-title-input').inputValue().catch(() => '<missing>');
assert(titleVal === 'Record 3 demo videos', `Editor shows correct title (got "${titleVal}")`);

// Back to Today
await page.locator('.ge-back').click();
await page.waitForTimeout(300);
const backToToday = await page.locator('#view-today').evaluate(el => !el.hidden);
assert(backToToday, 'Back button returns to Today');
await page.screenshot({ path: `${OUT}/03-back-to-today.png` });

// ========== PLAN → click card → full page ==========
logs.push('\n=== FROM PLAN ===');
await page.evaluate(() => { if (typeof switchView === 'function') switchView('plan'); });
await page.waitForTimeout(700);
await page.screenshot({ path: `${OUT}/04-plan-initial.png` });

const planCards = await page.locator('.cd-plan .wcard').count();
assert(planCards >= 3, `Plan has wcards (got ${planCards})`);

await page.locator('.cd-plan .wcard').first().locator('.ttl').click();
await page.waitForTimeout(500);
await page.screenshot({ path: `${OUT}/05-from-plan-edit.png` });

await assertFullPage('Plan→Edit');

// Back should return to Plan
await page.locator('.ge-back').click();
await page.waitForTimeout(300);
const backToPlan = await page.locator('#view-plan').evaluate(el => !el.hidden);
assert(backToPlan, 'Back button returns to Plan (not Today)');

// ========== Custom Rules drilldown stays a full page ==========
logs.push('\n=== CUSTOM RULES DRILLDOWN ===');
await page.evaluate(() => openWeeklyGoalEdit('wg1'));
await page.waitForTimeout(400);
await page.locator('.ge-row').click(); // Custom rules row
await page.waitForTimeout(400);
await page.screenshot({ path: `${OUT}/06-custom-rules.png` });

const crModalHidden = await page.locator('#modal-overlay').evaluate(el => el.hidden);
assert(crModalHidden, 'Custom rules: modal-overlay still hidden (full page, not modal)');

const crPage = await page.locator('.cr-page').count();
assert(crPage === 1, 'Custom rules: .cr-page rendered');

// SUMMARY
logs.push(`\n=== SUMMARY: ${passed} passed, ${failed} failed ===`);
writeFileSync(`${OUT}/console.log`, logs.join('\n'));
console.log(logs.join('\n'));

await browser.close();
process.exit(failed > 0 ? 1 : 0);

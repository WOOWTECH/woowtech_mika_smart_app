const { chromium } = require(process.env.PLAYWRIGHT_MODULE || 'playwright');
const fs = require('fs'), assert = require('node:assert/strict');
const source = fs.readFileSync(require('path').resolve(__dirname, '../../app/src/main/assets/woowtechbot/workspace-controls.js'), 'utf8');
const script = skin => source.replace('__WOOW_CONFIGURATION__', JSON.stringify({skin, services: 'Services', notifications: 'Notifications'}));
(async () => {
  const browser = await chromium.launch({headless: true, executablePath: process.env.CHROME_EXECUTABLE});
  try {
    const page = await browser.newPage({viewport: {width: 390, height: 844}});
    await page.setContent('<html><head></head><body><div data-look="app"><aside id="sidebar"><header data-sidebar-top-slot><button id="original">New conversation</button></header></aside><textarea id="draft">preserve draft</textarea></div></body></html>');
    assert.equal(await page.evaluate(script('midnight')), true);
    assert.equal(await page.evaluate(script('midnight')), true);
    assert.equal(await page.locator('.woow-workspace-controls').count(), 1);
    assert.equal(await page.locator('.woow-workspace-controls a').count(), 2);
    assert.equal(await page.locator('head style').count(), 1);
    // Phones keep the site's mobile round button (40px).
    assert.equal(await page.locator('.woow-workspace-controls a').first().evaluate(a => a.getBoundingClientRect().width), 40);
    assert.equal(await page.locator('#original').count(), 1);
    assert.equal(await page.locator('#draft').inputValue(), 'preserve draft');
    // The real phone header contains a flexible site spacer next to the injected controls.
    // Keep notifications beside the site's new-chat button instead of halfway across the row.
    const phone = await browser.newPage({viewport: {width: 390, height: 844}});
    await phone.setContent(`<html><head><style>
      *{box-sizing:border-box} body{margin:0}
      [data-sidebar-top-row]{display:flex;align-items:center;width:390px;padding:0 8px 0 16px}
      [data-sidebar-top-slot]{display:flex;align-items:center;min-width:0;flex:1}
      [data-sidebar-top-spacer]{min-width:0;flex:1}
      [data-sidebar-top-buttons]{display:flex;flex-shrink:0;align-items:center}
      #new-chat{width:40px;height:40px}
    </style></head><body><div data-look="app"><div data-sidebar-top-row>
      <div data-sidebar-top-slot><div data-sidebar-top-spacer></div><div data-sidebar-top-switcher></div></div>
      <div data-sidebar-top-buttons><button id="new-chat">+</button></div>
    </div></div></body></html>`);
    assert.equal(await phone.evaluate(script('midnight')), true);
    const phoneLayout = await phone.evaluate(() => {
      const service = document.querySelector('a[href="woowtech-ui://services"]').getBoundingClientRect();
      const notifications = document.querySelector('a[href="woowtech-ui://notifications"]').getBoundingClientRect();
      const next = document.querySelector('#new-chat').getBoundingClientRect();
      return {serviceLeft: service.left, notificationsRight: notifications.right, nextLeft: next.left};
    });
    assert.ok(phoneLayout.serviceLeft < 50, 'services remains near the left edge');
    assert.ok(phoneLayout.nextLeft - phoneLayout.notificationsRight <= 24, 'notifications is beside new chat');
    assert.ok(phoneLayout.notificationsRight > 290, 'notifications stays on the right half');
    await phone.close();
    for (const [skin, colorScheme] of [['daylight', 'light'], ['midnight', 'dark']]) {
      assert.equal(await page.evaluate(script(skin)), true);
      assert.equal(await page.locator('html').getAttribute('data-skin'), skin);
      assert.equal(await page.evaluate(() => document.documentElement.style.colorScheme), colorScheme);
      assert.equal(await page.locator('#draft').inputValue(), 'preserve draft');
    }
    // Normal mobile chat: the list is mounted but closed, not unsupported.
    await page.evaluate(() => { document.querySelector('#sidebar').style.display = 'none'; });
    assert.equal(await page.locator('.woow-workspace-controls').isVisible(), false);
    assert.equal(await page.evaluate(script('midnight')), true);
    await page.evaluate(() => { document.querySelector('#sidebar').style.display = ''; });
    assert.equal(await page.locator('.woow-workspace-controls').isVisible(), true);
    assert.equal(await page.locator('#draft').inputValue(), 'preserve draft');
    // React replacement is repaired by the observer, without a native reinjection.
    await page.evaluate(() => {
      const replacement = document.createElement('header'); replacement.dataset.sidebarTopSlot = '';
      replacement.innerHTML = '<button id="original">New conversation</button>';
      document.querySelector('[data-sidebar-top-slot]').replaceWith(replacement);
    });
    await page.waitForFunction(() => document.querySelectorAll('.woow-workspace-controls a').length === 2);
    assert.equal(await page.locator('#original').count(), 1);
    assert.equal(await page.locator('.woow-workspace-controls a').first().getAttribute('href'), 'woowtech-ui://services');
    // Reinjection must repair incomplete controls synchronously, not trust a marker.
    assert.equal(await page.evaluate(code => {
      document.querySelector('a[href="woowtech-ui://notifications"]').remove();
      return (0, eval)(code);
    }, script('daylight')), true);
    assert.equal(await page.locator('.woow-workspace-controls').count(), 1);
    assert.equal(await page.locator('.woow-workspace-controls a').count(), 2);
    await page.evaluate(() => document.querySelector('[data-sidebar-top-slot]').remove());
    assert.equal(await page.evaluate(script('midnight')), false);
    // A marker alone, or an unrelated slot outside the app, cannot suppress fallback.
    const unsupported = await browser.newPage();
    await unsupported.setContent('<div data-look="app"><textarea>draft</textarea></div><header data-sidebar-top-slot></header>');
    assert.equal(await unsupported.evaluate(script('midnight')), false);
    assert.equal(await unsupported.evaluate(script('daylight')), false);
    assert.equal(await unsupported.locator('.woow-workspace-controls').count(), 0);
    await unsupported.evaluate(() => {
      const slot = document.createElement('header'); slot.dataset.sidebarTopSlot = '';
      document.querySelector('[data-look="app"]').append(slot);
    });
    await unsupported.waitForFunction(() => document.querySelectorAll('.woow-workspace-controls a').length === 2);
    assert.equal(await unsupported.evaluate(script('midnight')), true);
    await unsupported.evaluate(() => document.querySelector('[data-look="app"]').remove());
    assert.equal(await unsupported.evaluate(script('midnight')), false);
    // Desktop sidebar (a tablet, or a phone in landscape): the site's top row as on woowtechbot 2026-11-29, an empty slot and
    // then its own 36px buttons 8px apart. Their classes there are bg-composer, ring-1 ring-inset (a 1px inset ring of
    // --color-inset) and text-ink/90, with the site's per-skin colours; checked in both skins.
    for (const [skin, colours] of [['midnight', '--color-composer:#1f1f1f;--color-inset:#1b1b1b;--color-ink:#f5f5f5'],
                                   ['daylight', '--color-composer:#fff;--color-inset:#e9e9e9;--color-ink:#1c1c1c']]) {
      const desktop = await browser.newPage({viewport: {width: 1280, height: 800}});
      await desktop.setContent(`<html><head><style>
        *,::before,::after{box-sizing:border-box}
        :root{--color-card:#262626;--color-hairline:#383838}
        [data-skin=${skin}]{${colours}}
        [data-sidebar-top-row]{position:relative;display:flex;height:60px;align-items:flex-start;padding:12px 16px 0;width:360px}
        [data-sidebar-top-slot]{min-width:0;flex:1}
        [data-sidebar-top-buttons]{position:relative;display:flex;flex-shrink:0;align-items:center;gap:8px}
        .site{display:flex;width:36px;height:36px;flex-shrink:0;align-items:center;justify-content:center;border:0;padding:0;border-radius:50%;
          background:var(--color-composer);box-shadow:inset 0 0 0 1px var(--color-inset);color:color-mix(in oklab,var(--color-ink) 90%,transparent)}
      </style></head><body><div data-look="app"><aside><div data-sidebar-top-row><div data-sidebar-top-slot></div>
        <div data-sidebar-top-buttons><button class="site" id="search">S</button><button class="site" id="new">+</button></div>
      </div></aside></div></body></html>`);
      assert.equal(await desktop.evaluate(script(skin)), true);
      const layout = await desktop.evaluate(() => {
        const box = e => e.getBoundingClientRect(), style = e => getComputedStyle(e);
        const ours = [...document.querySelectorAll('.woow-workspace-controls a')], site = document.querySelector('#search');
        const look = e => ['backgroundColor', 'boxShadow', 'color', 'borderTopWidth'].map(k => style(e)[k]);
        return {
          sizes: ours.map(a => [box(a).width, box(a).height]),
          between: box(ours[1]).left - box(ours[0]).right,
          toSite: box(site).left - box(ours[1]).right,
          tops: [box(ours[0]).top, box(site).top],
          looks: [look(ours[0]), look(ours[1]), look(site)],
        };
      });
      assert.deepEqual(layout.sizes, [[36, 36], [36, 36]], skin);
      assert.equal(layout.between, 8, skin);
      assert.equal(layout.toSite, 8, `${skin}: the notifications button must keep 8px from the site's first button`);
      assert.equal(layout.tops[0], layout.tops[1], skin);
      assert.deepEqual(layout.looks[0], layout.looks[2], `${skin}: our button must look like the site's`);
      assert.deepEqual(layout.looks[1], layout.looks[2], skin);
      await desktop.close();
    }
    console.log('PASS: repeat injection, original controls, draft retention, both themes, hidden chat sidebar, React slot replacement, incomplete controls repair, missing slot/app fallback, late slot recovery, and the desktop sidebar in both skins (36px, 8px apart and from the site\'s buttons, its look)');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });

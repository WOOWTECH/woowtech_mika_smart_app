/* iOS presentation controls, derived from Android 0a78edb2 / preview06. Runs in an isolated WKContentWorld. No cookie/storage/content reads, network calls, or native JS interface. */
(function (config) {
  const root = document.documentElement;
  const existing = window.__woowWorkspaceAppearance;
  if (existing) return existing(config);
  function appearance(skin) {
    if (root.dataset.skin !== skin) root.dataset.skin = skin;
    const colorScheme = skin === 'midnight' ? 'dark' : 'light';
    if (root.style.colorScheme !== colorScheme) root.style.colorScheme = colorScheme;
  }
  const style = document.createElement('style');
  style.textContent = `
    [data-sidebar-top-slot]:has(>.woow-workspace-controls){gap:8px}
    .woow-workspace-controls{display:flex;flex:1;align-items:center;justify-content:space-between;gap:8px;padding:0 12px;min-width:0;pointer-events:auto;-webkit-app-region:no-drag}
    .woow-workspace-controls a{display:flex;align-items:center;justify-content:center;flex-shrink:0;width:40px;height:40px;border-radius:50%;border:1px solid var(--color-hairline);background:var(--color-card);color:var(--color-ink);text-decoration:none}
    .woow-workspace-controls a:focus-visible{outline:2px solid var(--color-accent,#7fc0ff);outline-offset:3px}
    .woow-workspace-controls svg{width:20px;height:20px;fill:none;stroke:currentColor;stroke-width:1.6;stroke-linecap:round;stroke-linejoin:round}
    /* The phone's site spacer otherwise competes with these flexible controls and centres the bell. */
    @media(max-width:767px){[data-sidebar-top-slot]:has(>.woow-workspace-controls)>[data-sidebar-top-spacer]{display:none}}
    /* Desktop sidebar (768px+): the site's own round buttons right of the slot are 36px, 8px apart, on the composer colour
       with a 1px inset ring of the inset colour and 90 % ink; ours look the same and keep 8px from the first of them
       (Android saw it on POCO in landscape, 2026-11-29; Android PR #76). */
    @media(min-width:768px){.woow-workspace-controls{padding:0;gap:8px;justify-content:flex-end;margin-right:8px}.woow-workspace-controls a{width:36px;height:36px;border:0;background:var(--color-composer,var(--color-card));box-shadow:inset 0 0 0 1px var(--color-inset,var(--color-hairline));color:color-mix(in oklab,var(--color-ink) 90%,transparent)}}
  `;
  document.head.append(style);
  const glyphs = {
    services: '<path d="M4 7h16m-4-4 4 4-4 4M20 17H4m4-4-4 4 4 4"/>',
    notifications: '<path d="M5 9a7 7 0 0 1 14 0c0 7 2 7 2 9H3c0-2 2-2 2-9M10 22h4"/>'
  };
  const slots = () => document.querySelectorAll('[data-look="app"] [data-sidebar-top-slot]');
  // The App Store app adds no 🔔 while its bot push is off (config.actions); an older configuration means both.
  const actions = () => config.actions || ['services', 'notifications'];
  function complete(controls) {
    return controls && controls.querySelectorAll('a').length === actions().length && actions().every(action =>
      controls.querySelector('a[href="woowtech-ui://' + action + '"]'));
  }
  function attach() {
    for (const slot of slots()) {
      const previous = slot.querySelector(':scope > .woow-workspace-controls');
      if (complete(previous)) {
        for (const action of actions()) {
          const button = previous.querySelector('a[href="woowtech-ui://' + action + '"]');
          if (button.getAttribute('aria-label') !== config[action]) button.setAttribute('aria-label', config[action]);
        }
        continue;
      }
      if (previous) previous.remove();
      const controls = document.createElement('div'); controls.className = 'woow-workspace-controls';
      for (const action of actions()) {
        const button = document.createElement('a');
        button.href = 'woowtech-ui://' + action;
        button.setAttribute('role', 'button');
        button.setAttribute('aria-label', config[action]);
        button.setAttribute('aria-haspopup', 'dialog');
        button.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true">' + glyphs[action] + '</svg>';
        controls.append(button);
      }
      slot.prepend(controls);
    }
  }
  let queued = false;
  new MutationObserver(() => {
    if (!queued) { queued = true; requestAnimationFrame(() => { queued = false; attach(); }); }
  }).observe(root, {childList:true, subtree:true});
  // Mobile chat keeps its list/sidebar mounted but hidden. Test installed controls,
  // not visibility, so opening a chat never adds a duplicate native toolbar.
  // Reattach synchronously on reinjection, including while React replaces a slot.
  window.__woowWorkspaceAppearance = next => {
    config = next;
    appearance(config.skin);
    attach();
    return Array.from(slots()).some(slot => complete(slot.querySelector(':scope > .woow-workspace-controls')));
  };
  return window.__woowWorkspaceAppearance(config);
})(__WOOW_CONFIGURATION__)

((openKey, notificationCategory) => {
  const chatOrigin = location.origin === 'https://chat.x.com';
  const hostOk = chatOrigin || /^https:\/\/(?:(?:www|mobile)\.)?(?:x|twitter)\.com$/.test(location.origin);
  if (!hostOk || window !== window.top) return null;
  const path = location.pathname.replace(/\/$/, '');
  const notificationPage = /^\/notifications(?:\/|$)/.test(path);
  const chatPage = chatOrigin || /^\/(?:i\/chat|messages)(?:\/|$)/.test(path);
  if (!notificationPage && !chatPage) return null;
  let root = document.querySelector('[data-testid="primaryColumn"], main, [role="main"]') || document.body;
  const scopes = [document.body];
  if (chatPage) {
    // X can put the inbox under an open shadow root or a same-origin frame.
    // Walk nested scopes too; the outer host need not have a chat-specific ID.
    for (let i = 0; i < scopes.length && i < 24; i++) {
      for (const host of scopes[i].querySelectorAll('*')) {
        if (scopes.length >= 24) break;
        if (host.shadowRoot) scopes.push(host.shadowRoot);
        if (host.localName === 'iframe') {
          try {
            const body = host.contentDocument?.body;
            if (body) scopes.push(body);
          } catch (_) {}
        }
      }
    }
    const score = (scope) =>
      100 * scope.querySelectorAll('[role="log"], [role="option"], [data-conversation-id], [data-testid*="conversation" i], [data-testid^="dm-"]').length +
      scope.querySelectorAll('img, [role="listitem"], button, [role="button"], input').length;
    const nestedScopes = scopes.slice(1);
    const activeNested = nestedScopes.filter((sc) => score(sc) > 0 || (sc.textContent || '').trim().length > 0);
    const candidateScopes = activeNested.length > 0 ? activeNested : scopes;
    root = candidateScopes.map((scope) => ({ scope, score: score(scope) }))
      .reduce((best, candidate) => candidate.score > best.score ? candidate : best).scope;
  }
  const AVATAR_URL_RE = /^https:\/\/(?:pbs\.twimg\.com\/(?:profile_images|default_profile_images|dm_group_avatar|dm_group_img)\/|abs\.twimg\.com\/sticky\/default_profile_images\/)/;
  const DEFAULT_AVATAR_RE = /default_profile_images\//i;
  const BG_AVATAR_RE = /url\(\s*['"]?(https:\/\/(?:pbs\.twimg\.com\/(?:profile_images|default_profile_images|dm_group_avatar|dm_group_img)\/|abs\.twimg\.com\/sticky\/default_profile_images\/)[^'"()\s]+)['"]?\s*\)/;
  const upgradeAvatarUrl = (url) => (typeof url === 'string' && url.startsWith('https://pbs.twimg.com/')
    ? url.replace('_normal.', '_bigger.') : (url || ''));
  const isEmojiImg = (el) => {
    if (!el || el.tagName !== 'IMG') return false;
    const src = el.getAttribute('src') || el.currentSrc || '';
    const alt = el.getAttribute('alt') || '';
    if (!alt) return false;
    return /emoji|twemoji|abs-0\.twimg\.com\/emoji|abs\.twimg\.com\/emoji/i.test(src);
  };
  const BLOCK_TAG_RE = /^(?:DIV|P|LI|SECTION|ARTICLE|HEADER|FOOTER|H[1-6]|TR|DT|DD|BLOCKQUOTE|PRE|UL|OL|ASIDE|MAIN)$/;
  const text = (node, max = 2000) => {
    if (!node) return '';
    if (node.querySelector && node.querySelector('img[src*="emoji" i], img[src*="twemoji" i]')) {
      let out = '';
      const pushBreak = () => {
        if (out && !out.endsWith('\n')) out += '\n';
      };
      const walk = (el) => {
        if (out.length >= max) return;
        for (let c = el.firstChild; c; c = c.nextSibling) {
          if (out.length >= max) break;
          if (c.nodeType === 3) {
            out += c.nodeValue || '';
          } else if (c.nodeType === 1) {
            const tag = c.tagName;
            if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'SVG' || c.hasAttribute('hidden') || c.getAttribute('aria-hidden') === 'true') {
              continue;
            }
            if (tag === 'IMG') {
              if (isEmojiImg(c)) out += c.getAttribute('alt') || '';
            } else if (tag === 'BR') {
              out += '\n';
            } else if (BLOCK_TAG_RE.test(tag)) {
              pushBreak();
              walk(c);
              pushBreak();
            } else {
              walk(c);
            }
          }
        }
      };
      walk(node);
      const clean = out.replace(/[ \t]+\n/g, '\n').replace(/\n[ \t]+/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
      if (clean) return clean.slice(0, max);
    }
    return (node?.innerText ?? node?.textContent ?? '').trim().slice(0, max);
  };
  const hasEmbeddedChatScope = scopes.length > 1;
  const xchatReady = Boolean(
    chatOrigin ||
    hasEmbeddedChatScope ||
    root.querySelector('[data-testid^="dm-"], [data-testid="conversation"], [data-testid="DMDrawer"], [role="log"]')
  );
  const page = { rows: [], messages: [], conversation: '', title: '', headerAvatar: '', locked: false, empty: false, opened: false,
    xchatReady, hasOlderMessages: false, scrollerInfo: null, diag: '',
    embeddedChat: !chatOrigin && chatPage && Array.from(document.querySelectorAll('iframe[src]')).some((frame) => {
      try { return new URL(frame.src).origin === 'https://chat.x.com'; } catch (_) { return false; }
    }) };
  const visible = (node) => !node.closest('[hidden], [aria-hidden="true"], [inert]');
  const hash = (value) => {
    let result = 2166136261;
    for (let i = 0; i < value.length; i++) result = Math.imul(result ^ value.charCodeAt(i), 16777619);
    return (result >>> 0).toString(36);
  };
  const href = (node) => {
    try {
      const value = node.getAttribute('href');
      if (!value) return '';
      const link = new URL(value, node.ownerDocument.baseURI);
      const pathname = link.pathname.replace(/\/$/, '');
      if (chatPage && link.origin === 'https://chat.x.com' && /^\/(?:i\/chat\/|messages\/|chat\/|conversation\/)?[A-Za-z0-9_-]*\d[A-Za-z0-9_-]*$/.test(pathname)) {
        return link.origin + pathname;
      }
      return link.origin === location.origin ? pathname : '';
    } catch (_) { return ''; }
  };
  const firstSrcsetUrl = (srcset) => {
    if (typeof srcset !== 'string' || !srcset) return '';
    const m = /https:\/\/[^\s,]+/.exec(srcset);
    return m ? m[0] : '';
  };
  const avatarInScope = (scope) => {
    if (!scope) return '';
    let fallbackDefault = '';
    const consider = (candidate) => {
      if (typeof candidate !== 'string' || !AVATAR_URL_RE.test(candidate)) return '';
      if (!DEFAULT_AVATAR_RE.test(candidate)) return upgradeAvatarUrl(candidate);
      if (!fallbackDefault) fallbackDefault = candidate;
      return '';
    };
    for (const image of scope.querySelectorAll('img')) {
      for (const candidate of [image.currentSrc, image.src, image.getAttribute('src'), image.getAttribute('data-src'), firstSrcsetUrl(image.getAttribute('srcset'))]) {
        const real = consider(candidate);
        if (real) return real;
      }
    }
    for (const styled of scope.querySelectorAll('[style*="profile_images"], [style*="dm_group_"], [style*="background-image"], [data-testid*="avatar" i], [data-testid*="Avatar" i]')) {
      const inlineBg = styled.style?.backgroundImage || '';
      const m1 = BG_AVATAR_RE.exec(inlineBg);
      if (m1) {
        const real = consider(m1[1]);
        if (real) return real;
      }
      try {
        const compBg = styled.ownerDocument.defaultView?.getComputedStyle(styled)?.backgroundImage || '';
        const m2 = BG_AVATAR_RE.exec(compBg);
        if (m2) {
          const real = consider(m2[1]);
          if (real) return real;
        }
      } catch (_) {}
    }
    return fallbackDefault;
  };
  const avatar = (node) => {
    const direct = avatarInScope(node);
    if (direct) return direct;
    const rowHost = node?.closest?.('[data-testid^="dm-conversation-item"], [role="option"], [role="listitem"]');
    if (rowHost && rowHost !== node) return avatarInScope(rowHost);
    return '';
  };
  const clock = (node) => text(node.querySelector('time, [data-testid="timestamp"]'), 80);
  const cleanId = (value) => /^[A-Za-z0-9:_-]{1,160}$/.test(value || '') ? value : '';
  const nodes = (scope, selector) => Array.from(scope.querySelectorAll(selector))
    .filter((node) => visible(node) && !node.parentElement?.closest(selector));
  const heading = root.querySelector('h1, [role="heading"][aria-level="1"], h2');
  page.title = text(heading, 160);

  if (notificationPage) {
    const timeline = Array.from(document.querySelectorAll('[role="tablist"]')).find((list) =>
      visible(list) && (list.querySelector('[role="tab"][href^="/notifications"]') ||
        /notifications|通知/i.test(list.getAttribute('aria-label') || '')));
    if (notificationCategory) {
      const categories = {
        '/notifications': /^(?:all|全部|所有)$/i,
        '/notifications/verified': /^(?:verified|priority|已认证|已認證|优先|優先)$/i,
        '/notifications/mentions': /^(?:mentions|提及)$/i
      };
      const tabs = Array.from(timeline?.querySelectorAll('[role="tab"]') || []).filter(visible);
      const isSelected = (item) => !!item && (
        item.getAttribute('aria-selected') === 'true' ||
        item.getAttribute('aria-current') === 'page' ||
        !!item.querySelector('[aria-selected="true"], [aria-current="page"]')
      );
      const tab = tabs.find((item) => (href(item) || href(item.querySelector('a[href]') || item)) === notificationCategory) ||
        tabs.find((item) => categories[notificationCategory]?.test(item.getAttribute('aria-label') || text(item, 80))) ||
        (tabs.length === 3 ? tabs[Object.keys(categories).indexOf(notificationCategory)] : null);
      const otherSelected = tabs.some((item) => item !== tab && isSelected(item));
      const pathMatches = path === notificationCategory ||
        (notificationCategory === '/notifications' && path === '/notifications/all');
      if (tab && !isSelected(tab) && (!pathMatches || otherSelected)) {
        const previous = window.__qwitterNotificationSelection;
        if (!previous || previous.tab !== tab || Date.now() - previous.at > 3500) {
          window.__qwitterNotificationSelection = { tab, at: Date.now() };
          tab.click();
        }
        return null;
      }
      if (!tab && !pathMatches) return null;
      if (tab && window.__qwitterNotificationSelection?.tab === tab) {
        delete window.__qwitterNotificationSelection;
      }
    }
    root = document.querySelector('[data-testid="primaryColumn"]') || root;
    const candidates = nodes(root, '[data-testid="notification"], [data-testid="notification-cell"], article, [role="article"], [data-testid="cellInnerDiv"]');
    const seen = new Set();
    for (const node of candidates.slice(0, 90)) {
      if (node.querySelector('[data-testid="emptyState"], [data-testid="empty_state_header_text"], [role="tablist"], [role="progressbar"]')) {
        continue;
      }
      const itemSelector = '[data-testid="notification"], [data-testid="notification-cell"], article, [role="article"]';
      let item = node.matches(itemSelector) ? node : node.querySelector(itemSelector);
      if (!item && node.matches('[data-testid="cellInnerDiv"]')) {
        // Modern X notifications can render non-article rows inside cellInnerDiv (e.g. div[role="link"]).
        const cellText = text(node, 200);
        if (cellText.length >= 4 && node.querySelector('a[href], [role="link"], img, svg')) {
          item = node.querySelector('[role="link"], a[href]') ? node : null;
        }
      }
      if (!item) continue;
      const titleNode = item.querySelector('[data-testid="notificationText"], [data-testid="notification-text"], [data-testid="User-Name"]');
      const note = text(titleNode || item, 1500) || (item.getAttribute('aria-label') || '').slice(0, 1500);
      if (!note) continue;
      const links = [node, ...node.querySelectorAll('a[href]')].map(href);
      const status = links.map((value) => value.match(/^(\/(?:[A-Za-z0-9_]{1,15}|i\/web)\/status\/\d{1,24})(?:\/(?:photo|video)\/\d+)?$/)?.[1])
        .find(Boolean);
      const target = status ||
        links.find((value) => /^\/[A-Za-z0-9_]{1,15}$/.test(value) &&
          !/^\/(?:home|explore|settings|notifications|premium|grok|messages|search|bookmarks|lists|compose|intent|login|logout|account|tos|privacy)$/i.test(value)) || '';
      const isPost = item.matches('article, [role="article"]');
      if (isPost && !status && !item.hasAttribute('data-notification-id') && !item.querySelector('[data-testid="tweetText"]')) continue;
      const time = clock(node);
      const notificationId = cleanId(item.getAttribute('data-notification-id'));
      const id = isPost && status && !notificationId ? 'n:post:' + status.split('/').pop() :
        'n:' + (notificationId || hash([target, note, time].join('\n')));
      if (seen.has(id)) continue;
      seen.add(id);
      const excerpt = text(item.querySelector('[data-testid="tweetText"]'), 1500);
      page.rows.push({ id, title: note.split('\n')[0].slice(0, 160), text: excerpt && excerpt !== note ? excerpt :
        note.includes('\n') ? note.split('\n').slice(1).join('\n') : '',
        path: target, avatar: avatar(item), time, unread: item.getAttribute('data-unread') === 'true',
        kind: isPost ? 'notification-post' : 'notification' });
    }
    page.empty = !page.rows.length && !!root.querySelector('[data-testid="emptyState"], [data-testid="empty_state_header_text"]');
    return page;
  }

  const gateQuery = 'input[type="password"], input[autocomplete="one-time-code"], ' +
    'input[inputmode="numeric"][maxlength="4"], input[type="tel"][maxlength="4"], ' +
    'input[data-testid*="passcode" i], [data-testid*="passcode" i] input, ' +
    'input[data-testid*="pin" i], [data-testid*="pin" i] input, ' +
    'input[name*="passcode" i], input[name*="pin" i], ' +
    'input[aria-label*="passcode" i], input[aria-label*="PIN" i]';
  const gate = Array.from(document.querySelectorAll(gateQuery)).find(visible) ||
    Array.from(root.querySelectorAll(gateQuery)).find(visible);
  const pinFields = [...document.querySelectorAll('input[inputmode="numeric"][maxlength="1"], input[type="tel"][maxlength="1"]'),
    ...root.querySelectorAll('input[inputmode="numeric"][maxlength="1"], input[type="tel"][maxlength="1"]')].filter(visible);
  const dialogHeading = document.querySelector('[role="dialog"] h1, [role="dialog"] h2, [role="dialog"] [role="heading"]') ||
    root.querySelector('[role="dialog"] h1, [role="dialog"] h2, [role="dialog"] [role="heading"]');
  const gateLabel = [
    text(dialogHeading, 200),
    text(root.querySelector('h1, h2, h3, [role="heading"]'), 200),
    text(document.querySelector('h1, h2'), 200)
  ].filter(Boolean).join(' ');
  const pinPath = /\/(?:pin|passcode|recovery)(?:\/|$)/i.test(path);
  if (pinPath || (gate && visible(gate)) || pinFields.length >= 4 ||
    /(?:enter|create|verify|recover|set up|forgot).{0,24}(?:pin|passcode)|(?:输入|輸入|验证|驗證|恢复|恢復|设置|設定|创建|創建).{0,16}(?:PIN|密码|密碼|通行码|通行碼|口令)/i.test(gateLabel)) {
    page.locked = true;
    return page;
  }
  const conversationPath = /^(?:\/(?:i\/chat|messages)\/(?:(?:c|group|dm)\/)?|https:\/\/chat\.x\.com\/(?:i\/chat\/|messages\/|chat\/|conversation\/|c\/|group\/)?)(?!pin$|passcode$|recovery$|settings$|new$|compose$|requests$)(?=[A-Za-z0-9_-]{0,127}\d)[A-Za-z0-9_-]{1,128}$/i;
  const containerTestId = /(?:list|container|wrapper|header|footer|drawer|panel|scroller|scroll|viewport|sidebar|section|empty|search|toolbar|nav|overlay|scope)/i;
  const optionSelector = '[data-testid^="dm-conversation-item-"], [role="option"], [data-testid="conversation"], [data-testid="conversation-item"], ' +
    '[data-testid="conversationItem"], [data-testid="conversationEntry"], [data-testid="dmConversationEntry"], ' +
    '[data-testid="dm-conversation-item"], [data-testid="xchat-conversation-item"], [data-conversation-id], ' +
    'a[href*="/messages/"], a[href*="/i/chat/"], a[href^="https://chat.x.com/"]' +
    (chatOrigin ? ', a[href^="/"]' : '');
  const isContainerNode = (node) => {
    const tid = node.getAttribute('data-testid') || '';
    if (tid && !tid.startsWith('dm-conversation-item-') && containerTestId.test(tid)) return true;
    const chatLinks = new Set(Array.from(node.querySelectorAll('a[href*="/i/chat/"], a[href*="/messages/"]'))
      .map(href).filter((u) => conversationPath.test(u)));
    if (chatLinks.size >= 2) return true;
    return false;
  };
  let conversations = nodes(root, optionSelector).filter((node) =>
    !node.closest('[role="log"], [data-testid="dm-message-list"], [data-testid="dm-message-scroller"], nav, [role="navigation"]') &&
    !isContainerNode(node) &&
    (!node.matches('a[href]') || conversationPath.test(href(node))));
  const canRunGenericConvFallback = !(/^\/i\/chat(?:\/|$)/i.test(path) && !xchatReady);
  if (canRunGenericConvFallback && conversations.length <= 1 && !conversationPath.test(chatOrigin ? location.origin + path : path)) {
    const candidates = Array.from(root.querySelectorAll('[role="listitem"], [role="button"], button, [tabindex="0"], a[href]'))
      .filter((node) => {
        if (!visible(node) || node.closest('nav, [role="navigation"], [role="banner"], [role="log"], [data-testid="dm-message-list"], [data-testid="SideNav_AccountSwitcher_Button"], [data-testid="sidebarColumn"], form, header')) return false;
        const tid = node.getAttribute('data-testid') || '';
        if (/(?:SideNav|AccountSwitcher|AppTabBar|TweetButton|PrimaryNav)/i.test(tid)) return false;
        if (isContainerNode(node)) return false;
        const lines = text(node, 1200).split(/\n+/).filter(Boolean);
        const identity = avatar(node) ||
          node.querySelector('img, [role="img"], [data-testid*="avatar" i], [data-testid*="UserAvatar" i], [style*="profile_images"]') ||
          (node.matches('a[href]') && conversationPath.test(href(node)));
        return !!identity && lines.length >= 2 && lines.length <= 8;
      });
    const matches = new Set(candidates);
    const fallbackConvs = [];
    for (const node of candidates) {
      let nested = false;
      for (let parent = node.parentElement; parent; parent = parent.parentElement) {
        if (matches.has(parent)) {
          nested = true;
          break;
        }
      }
      if (!nested) fallbackConvs.push(node);
    }
    if (fallbackConvs.length > conversations.length) {
      conversations = fallbackConvs;
    }
  }
  const BOGUS_CHAT_TITLE_RE = /^(?:成员|成員|members?|participants?|请求|請求|requests?|搜索|搜尋|search|私信|messages?|加密私信|已加密|encrypted|正在加载.*|加载中.*|loading.*)$/i;
  const REL_TIME_LINE_RE = /^(?:刚刚|剛剛|刚才|just\s*now|now|昨天|前天|yesterday|\d+\s*(?:秒|分钟|分鐘|小时|小時|天|日|周|週|星期|个月|個月|月|年)(?:前)?|\d+\s*[smhdwy]|(?:上午|下午|凌晨|中午)?\s*\d{1,2}[:：]\d{2}(?:\s*[ap]\.?m\.?)?|\d{4}[./-]\d{1,2}[./-]\d{1,2}|\d{1,2}[./-]\d{1,2}|\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2}(?:,\s*\d{4})?)$/i;
  const SEPARATOR_LINE_RE = /^[·•・\-—|]+$/;
  const HANDLE_LINE_RE = /^@([A-Za-z0-9_]{1,15})$/;
  const known = new Set();
  for (const node of conversations.slice(0, 100)) {
    const links = [node, ...node.querySelectorAll('a[href]')].map(href);
    let target = links.find((value) => conversationPath.test(value)) || '';
    const tid = node.getAttribute('data-testid') || '';
    const tidIdMatch = /^dm-conversation-item-([A-Za-z0-9:_-]+)$/.exec(tid);
    const tidConvId = tidIdMatch ? tidIdMatch[1].replace(/:/g, '-') : '';
    if (!target && tidConvId && /\d/.test(tidConvId)) {
      target = '/i/chat/' + tidConvId;
    }
    const rawLines = text(node, 1200).split(/\n+/).map((value) => value.trim()).filter((value) => value && !SEPARATOR_LINE_RE.test(value));
    const explicitName = node.querySelector('[data-testid="User-Name"], [data-testid="conversation-name"], ' +
      '[data-testid="conversationName"], [data-testid="conversationTitle"], [data-testid="dmConversationName"]');
    let rowHandle = '';
    let rowTime = clock(node);
    const bodyLines = [];
    let rawTitle = text(explicitName, 150).split(/\n+/)[0]?.trim() || '';
    for (let li = 0; li < rawLines.length; li++) {
      const line = rawLines[li];
      const hm = HANDLE_LINE_RE.exec(line);
      if (hm) {
        if (!rowHandle) rowHandle = hm[1];
        continue;
      }
      if (!rawTitle && !REL_TIME_LINE_RE.test(line)) {
        rawTitle = line;
        continue;
      }
      if (!rowTime && REL_TIME_LINE_RE.test(line)) {
        rowTime = line;
        continue;
      }
      if (line === rawTitle && bodyLines.length === 0) continue;
      if (line === rowTime) continue;
      if (!BOGUS_CHAT_TITLE_RE.test(line)) {
        bodyLines.push(line);
      }
    }
    if (!rawTitle) {
      rawTitle = (node.getAttribute('aria-label') || '').split(/\n+/)[0]?.trim().slice(0, 150) || '';
    }
    const title = BOGUS_CHAT_TITLE_RE.test(rawTitle) ? '' : rawTitle.slice(0, 150);
    const picture = avatar(node);
    if (!title && !target && !tidConvId) continue;
    const key = 'c:' + (cleanId(target.split('/').pop()) || cleanId(tidConvId) || cleanId(node.getAttribute('data-conversation-id')) || hash((title || 'chat') + '\n' + picture));
    if (known.has(key)) continue;
    known.add(key);
    if (openKey && key === openKey) {
      window.__qyxChatOpened = { key, from: path, to: '' };
      (node.querySelector('a[href]') || node).click();
      page.opened = true;
      return page;
    }
    if (node.getAttribute('aria-selected') === 'true' || node.getAttribute('data-selected') === 'true') page.conversation = key;
    page.rows.push({ id: key, title, handle: rowHandle, text: bodyLines.join('\n').slice(0, 600), time: rowTime,
      avatar: picture, path: target, unread: node.getAttribute('data-unread') === 'true', kind: 'chat' });
  }
  // If caller asked to click/open a specific conversation key and it wasn't found yet, return without
  // scraping stale messages, while still populating page.conversation from URL so caller can detect a stuck detail route.
  const qualify = (pathname) => chatOrigin ? location.origin + pathname : pathname;
  if (openKey) {
    const rk = conversationPath.test(qualify(path)) ? path.split('/').pop() : '';
    if (!page.conversation && rk) page.conversation = 'c:' + rk;
    return page;
  }
  const convHeader = root.querySelector('[data-testid="dm-conversation-header"]');
  if (convHeader) {
    page.headerAvatar = avatarInScope(convHeader);
    const headerUser = convHeader.querySelector('[data-testid="dm-conversation-username"]');
    if (headerUser && text(headerUser, 150)) page.title = text(headerUser, 150);
  }
  const dmMessageList = scopes.map((scope) => scope.querySelector('[data-testid="dm-message-list"]')).find((el) => el && visible(el));
  const dmMessageScroller = scopes.map((scope) => scope.querySelector('[data-testid="dm-message-scroller"]')).find((el) => el && visible(el));
  const roleLog = scopes.map((scope) => scope.querySelector('[role="log"]'))
    .find((log) => log && visible(log) && log.querySelector('article, [role="article"], [role="listitem"], [data-message-id], [data-testid]'));
  const messageLog = dmMessageList || dmMessageScroller || roleLog || null;
  const scrollerEl = dmMessageScroller || (messageLog && messageLog.scrollHeight > messageLog.clientHeight + 20 ? messageLog : null);
  if (scrollerEl && scrollerEl.clientHeight > 0) {
    const colRev = scrollerEl.ownerDocument.defaultView?.getComputedStyle(scrollerEl)?.flexDirection === 'column-reverse';
    const maxSpan = Math.max(0, scrollerEl.scrollHeight - scrollerEl.clientHeight);
    const atTop = maxSpan <= 24 || (colRev ? Math.abs(scrollerEl.scrollTop) >= maxSpan - 24 : scrollerEl.scrollTop <= 24);
    page.hasOlderMessages = maxSpan > 32 && !atTop;
    page.scrollerInfo = {
      scrollTop: Math.round(scrollerEl.scrollTop),
      scrollHeight: Math.round(scrollerEl.scrollHeight),
      clientHeight: Math.round(scrollerEl.clientHeight),
      colRev,
      atTop
    };
  }
  const isMsgContainer = (el) => {
    const tid = el.getAttribute('data-testid') || '';
    return /^(?:dm-message-list|dm-message-list-container|dm-message-scroller|dm-message-list-spinner-slot|dm-message-list-loading-indicator|dm-message-list-composer-spacer|dm-conversation-panel|dm-conversation-content|dm-conversation-header|dm-file-drop-overlay|dm-screen-capture-scope|message-status-slot|message-status-line|message-status-seen)$/i.test(tid);
  };
  let messages = nodes(messageLog || root, '[data-message-id], [data-testid^="dm-message-item"], [data-testid^="dm-message-row"], ' +
    '[data-testid^="dm-message-entry"], [data-testid^="dm-message-bubble"], [data-testid="dm-message"], ' +
    '[data-testid="messageEntry"], [data-testid="message-entry"], ' +
    '[data-testid="chat-message"], [data-testid="message-bubble"], [data-testid="chatMessage"], ' +
    '[data-testid="dmMessageEntry"], [data-testid="xchat-message"], [role="log"] [role="listitem"], ' +
    '[role="log"] article, [role="log"] [role="article"], [data-testid="dm-message-list"] article, ' +
    '[data-testid="dm-message-list"] [role="article"], [data-testid="dm-message-list"] [role="listitem"]')
    .filter((el) => !isMsgContainer(el));
  const PLACEHOLDER_MSG_RE = /^(?:正在加载私信|正在加载消息|正在加载|加载中|正在解密|解密中|loading(?:\s+messages)?|decrypting(?:\s+messages)?)[.。…]*$/i;
  const STATUS_ONLY_MSG_RE = /^(?:已发送|已發送|已送达|已送達|已读|已讀|已查看|已阅|已閱|未读|未讀|发送中|發送中|发送失败|發送失敗|sent|seen|delivered|read|sending|failed)(?:\s*·?\s*(?:(?:上午|下午|凌晨|中午)?\s*\d{1,2}[:：]\d{2}(?:\s*[ap]\.?m\.?)?))?$/i;
  const SYSTEM_BANNER_RE = /^(?:此对话已(?:开启)?端到端加密|消息已端到端加密|端到端加密|end-to-end encrypted|messages?\s+(?:in this chat\s+)?are\s+end-to-end\s+encrypted|encrypted messages?\s+are\s+protected|you can now chat|开始聊天|开始加密对话|成员|成員)$/i;
  const DATE_ONLY_RE = /^(?:今天|昨天|前天|today|yesterday|星期[一二三四五六日天]|周[一二三四五六日天]|(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)(?:day)?|\d{4}\s*年\s*\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|\d{4}[./-]\d{1,2}[./-]\d{1,2}|\d{1,2}[./-]\d{1,2}|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2}(?:,\s*\d{4})?)$/i;
  const XCHAT_MSG_TID_RE = /^message-(?:text-)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\d{6,24})$/i;
  // Structural virtualized-row fallback inside XChat's dm-message-list when explicit testids miss message rows!
  if (messageLog) {
    let rowHost = messageLog;
    for (let depth = 0; depth < 5; depth++) {
      const visChildren = Array.from(rowHost.children).filter((c) => visible(c) && c.getBoundingClientRect().height > 0);
      if (visChildren.length === 1 && visChildren[0].children.length > 1 &&
          !XCHAT_MSG_TID_RE.test(visChildren[0].getAttribute('data-testid') || '') &&
          !visChildren[0].hasAttribute('data-message-id')) {
        rowHost = visChildren[0];
      } else {
        break;
      }
    }
    const isRowValid = (child) => {
      if (!visible(child) || isMsgContainer(child)) return false;
      if (child.matches('header, footer, form, nav, [role="progressbar"]')) return false;
      const t = text(child, 200);
      const hasMedia = !!child.querySelector('img, video, a[href*="/status/"]');
      if (!t && !hasMedia) return false;
      if (!hasMedia && (DATE_ONLY_RE.test(t) || PLACEHOLDER_MSG_RE.test(t) || STATUS_ONLY_MSG_RE.test(t) || SYSTEM_BANNER_RE.test(t))) {
        return false;
      }
      return true;
    };
    const rowCandidates = Array.from(rowHost.children).filter(isRowValid);
    if (rowCandidates.length > messages.length) {
      messages = rowCandidates;
    }
    // If XChat groups multiple bubbles inside day/sender sections, split via explicit message-text nodes
    const textNodes = Array.from(messageLog.querySelectorAll('[data-testid="message-text"], [data-testid^="message-text-"], [data-testid="messageText"], [data-message-text]'))
      .filter((el) => visible(el) && !el.closest('[data-testid*="quote" i]'));
    if (textNodes.length > messages.length) {
      const bubbleRows = [];
      const seenRows = new Set();
      for (const tn of textNodes) {
        let host = tn;
        for (let p = tn.parentElement, step = 0; p && p !== messageLog && p !== rowHost && step < 4; p = p.parentElement, step++) {
          if (isMsgContainer(p)) break;
          const containedTexts = p.querySelectorAll('[data-testid="message-text"], [data-testid^="message-text-"], [data-testid="messageText"], [data-message-text]');
          if (containedTexts.length > 1) break;
          host = p;
        }
        if (!seenRows.has(host) && isRowValid(host)) {
          seenRows.add(host);
          bubbleRows.push(host);
        }
      }
      if (bubbleRows.length > messages.length) {
        messages = bubbleRows;
      }
    }
  }
  // Sort virtualized message rows by top-to-bottom visual coordinate so recycled DOM nodes never scramble order!
  if (messages.length > 1) {
    const withTop = messages.map((el, idx) => ({ el, idx, top: el.getBoundingClientRect().top }));
    if (withTop.some((x) => x.top !== 0)) {
      withTop.sort((a, b) => (Math.abs(a.top - b.top) > 1 ? a.top - b.top : a.idx - b.idx));
      messages = withTop.map((x) => x.el);
    }
  }
  const msgScopeTids = messageLog ? Array.from(new Set(
    Array.from(messageLog.querySelectorAll('[data-testid]')).map((el) => el.getAttribute('data-testid') || '').filter(Boolean)
  )).slice(0, 10).join(',') : '';
  const sampleTids = Array.from(new Set(
    Array.from(root.querySelectorAll('[data-testid]')).map((el) => el.getAttribute('data-testid') || '').filter(Boolean)
  )).slice(0, 8).join(',');
  const avCount = page.rows.filter((r) => !!r.avatar).length;
  page.diag = 'c=' + conversations.length + ';av=' + avCount + ';m=' + messages.length +
    ';sh=' + (scrollerEl ? scrollerEl.scrollHeight : 0) + '/' + (scrollerEl ? scrollerEl.clientHeight : 0) +
    '@' + (scrollerEl ? Math.round(scrollerEl.scrollTop) : 0) +
    (msgScopeTids ? ';mtids=' + msgScopeTids : ';tids=' + sampleTids);
  const messagePath = messageLog?.ownerDocument.location?.pathname.replace(/\/$/, '') || path;
  const conversationRoute = conversationPath.test(qualify(messagePath)) ? messagePath : path;
  const routeKey = conversationPath.test(qualify(conversationRoute)) ? conversationRoute.split('/').pop() : '';
  const shape = [document.querySelectorAll('iframe').length, root.querySelectorAll('img').length,
    root.querySelectorAll('[role="button"], button').length, conversations.length, messages.length].join(':');
  if (window.__qyxChatShape !== shape) {
    window.__qyxChatShape = shape;
    console.info('qyx-chat-dom:' + shape);
  }
  if (!page.conversation && routeKey) page.conversation = 'c:' + routeKey;
  const opened = window.__qyxChatOpened;
  if (opened && routeKey && conversationRoute !== opened.from) {
    if (!opened.to) opened.to = conversationRoute;
    if (opened.to === conversationRoute) page.conversation = opened.key;
  }
  const clockLabel = /^(?:(?:上午|下午|凌晨|中午)\s*)?\d{1,2}[:：]\d{2}(?::\d{2})?(?:\s*[ap]\.?m\.?)?$/i;
  const clockSuffix = /(?:^|\s)(?:(?:上午|下午|凌晨|中午)\s*)?\d{1,2}[:：]\d{2}(?::\d{2})?(?:\s*[ap]\.?m\.?)?$/i;
  const calendarLabel = /(?:^(?:今天|昨天|前天|today|yesterday)(?:\s|$)|\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|^\d{1,4}[./-]\d{1,2}[./-]\d{1,4}\b|\b(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2}\b)/i;
  const senderSelector = '[data-testid="message-sender"], [data-sender-name]';
  const messageBox = messageLog || root.host || root;
  const messageBounds = messageBox.getBoundingClientRect();
  const rtl = messageBox.ownerDocument.defaultView?.getComputedStyle(messageBox).direction === 'rtl';
  const fromSelf = (node, bodyNode) => {
    const flag = node.getAttribute('data-outgoing') ?? node.getAttribute('data-is-sent');
    if (flag === 'true' || flag === 'false') return flag === 'true';
    if (!messageBounds.width) return undefined;
    const measureTarget = (el) => {
      if (!el) return undefined;
      const r = el.getBoundingClientRect();
      if (!r.width || r.width > messageBounds.width * 0.88) return undefined;
      const diff = r.left - messageBounds.left - (messageBounds.right - r.right);
      if (Math.abs(diff) < messageBounds.width * 0.05) return undefined;
      return rtl ? diff < 0 : diff > 0;
    };
    const direct = measureTarget(node);
    if (direct !== undefined) return direct;
    const bodySide = measureTarget(bodyNode);
    if (bodySide !== undefined) return bodySide;
    for (const child of node.querySelectorAll('div, span, p')) {
      if (child.getBoundingClientRect().height < 14) continue;
      const side = measureTarget(child);
      if (side !== undefined) return side;
    }
    return undefined;
  };
  const precedingLabels = (node) => {
    const result = { sender: '', date: '' };
    const rect = node.getBoundingClientRect();
    for (let branch = node; branch && branch !== messageLog && branch !== root; branch = branch.parentElement) {
      let sibling = branch.previousElementSibling;
      for (let count = 0; sibling && count < 4; count++, sibling = sibling.previousElementSibling) {
        if (!visible(sibling)) continue;
        if (sibling.matches('article, [role="article"], [data-message-id]') ||
          sibling.querySelector('article, [role="article"], [data-message-id]')) break;
        const label = text(sibling, 161);
        if (!label || label.length > 160 || label.includes('\n')) continue;
        if (calendarLabel.test(label)) {
          if (!result.date) result.date = label.replace(/[，,]?\s*(?:上午|下午|凌晨|中午)?\s*\d{1,2}[:：]\d{2}(?:\s*[ap]\.?m\.?)?$/i, '').trim();
          break;
        }
        const named = sibling.matches(senderSelector) ? sibling : sibling.querySelector(senderSelector);
        const leaf = Array.from(sibling.querySelectorAll('span, div, p, bdi')).find((child) =>
          !child.childElementCount && text(child, 161) === label) || sibling;
        const labelRect = leaf.getBoundingClientRect();
        const aligned = rect.width > 0 && labelRect.width > 0 && labelRect.bottom <= rect.top + 3 &&
          rect.top - labelRect.bottom < 84 && Math.abs(labelRect.left - rect.left) < messageBounds.width * 0.15;
        if (!result.sender && (named || (aligned && !clockLabel.test(label) && !sibling.querySelector('button, input, img, [role="group"]')))) {
          result.sender = named ? (named.getAttribute('data-sender-name') || text(named, 150)) : label;
        }
      }
    }
    return result;
  };
  const seen = new Set();
  const messageAvatar = (node, bodyNode) => {
    let fallbackDefault = '';
    for (let parent = node, depth = 0; parent && parent !== messageLog && parent !== root && depth < 4;
      parent = parent.parentElement, depth++) {
      if (parent !== node && messages.some((other) => other !== node && parent.contains(other))) break;
      const images = Array.from(parent.querySelectorAll('img')).filter((image) => !bodyNode?.contains(image) &&
        !image.closest('[data-testid*="quote" i], [data-testid*="attachment" i]'));
      const pictures = Array.from(new Set(images.map((image) => image.currentSrc || image.src || image.getAttribute('src') || '')
        .filter((src) => AVATAR_URL_RE.test(src))));
      const realPictures = pictures.filter((src) => !DEFAULT_AVATAR_RE.test(src));
      if (realPictures.length === 1) return upgradeAvatarUrl(realPictures[0]);
      if (realPictures.length > 1) break;
      if (pictures.length === 1 && !fallbackDefault) fallbackDefault = pictures[0];
      if (pictures.length > 1) break;
    }
    return fallbackDefault;
  };
  const extractXChatMessageId = (node) => {
    const check = (el) => {
      if (!el || !el.getAttribute) return '';
      const tid = el.getAttribute('data-testid') || '';
      const m = XCHAT_MSG_TID_RE.exec(tid);
      return m ? m[1] : '';
    };
    const direct = check(node);
    if (direct) return direct;
    if (node && node.querySelectorAll) {
      for (const el of node.querySelectorAll('[data-testid^="message-"]')) {
        const hit = check(el);
        if (hit) return hit;
      }
    }
    return '';
  };
  const extractXChatReactions = (node, bodyNode) => {
    if (!node || !node.querySelectorAll) return [];
    const out = [];
    const seenEmoji = new Set();
    for (const btn of node.querySelectorAll('button')) {
      if (bodyNode && bodyNode.contains(btn)) continue;
      const tid = btn.getAttribute('data-testid') || '';
      if (/^message-(?:reaction|reply|overflow|download)-button/i.test(tid)) continue;
      if (btn.closest('[data-testid*="quote" i]')) continue;
      let emoji = '';
      const img = btn.querySelector('img[alt]');
      if (img && isEmojiImg(img)) {
        emoji = (img.getAttribute('alt') || '').trim();
      }
      const btnText = (btn.innerText || btn.textContent || '').trim();
      if (!emoji && btnText) {
        const cleaned = btnText.replace(/\d+/g, '').trim();
        if (cleaned && cleaned.length <= 8 && !/[A-Za-z\u4e00-\u9fff]/.test(cleaned)) {
          emoji = cleaned;
        }
      }
      if (!emoji || seenEmoji.has(emoji)) continue;
      seenEmoji.add(emoji);
      const numMatch = /\b(\d+)\b/.exec(btnText);
      const count = numMatch ? Math.max(1, Number(numMatch[1])) : 1;
      const cls = String(btn.className || '');
      const mine = btn.getAttribute('aria-pressed') === 'true' || cls.includes('bg-chat-accent');
      out.push({ emoji, count, mine });
    }
    return out;
  };
  let senderInGroup = '';
  let currentDate = '';
  for (const node of messages.slice(-150)) {
    const bodyNode = node.querySelector('[data-testid="message-text"], [data-testid^="message-text-"], [data-testid="messageText"], [data-message-text]');
    const original = text(bodyNode || node, 4000);
    const mediaImg = Array.from(node.querySelectorAll('img')).map((img) => img.currentSrc || img.src || img.getAttribute('src') || '')
      .find((src) => /^https:\/\/pbs\.twimg\.com\//.test(src) && !AVATAR_URL_RE.test(src)) || '';
    const sharedStatusHref = Array.from(node.querySelectorAll('a[href*="/status/"]')).map(href)
      .map((u) => u.match(/^(\/(?:[A-Za-z0-9_]{1,15}|i\/web)\/status\/\d{1,24})(?:\/|$)/)?.[1]).find(Boolean) || '';
    const hasVideo = !!node.querySelector('video');
    if (!original && !mediaImg && !sharedStatusHref && !hasVideo) continue;
    const senderNode = node.querySelector(senderSelector);
    const oldSender = text(senderNode, 150);
    const oldTime = clock(node);
    const labels = precedingLabels(node);
    if (labels.date && labels.date !== currentDate) {
      currentDate = labels.date;
      senderInGroup = '';
    }
    const fullText = (node.textContent || '').trim();
    const tailClock = Array.from(node.querySelectorAll('*')).reverse().find((child) => {
      const label = text(child, 80);
      return !child.childElementCount && !bodyNode?.contains(child) && clockLabel.test(label) &&
        fullText.endsWith(label) && fullText !== label;
    });
    const referencedLabel = (attribute) => (node.getAttribute(attribute) || '').split(/\s+/)
      .map((id) => text(node.getRootNode().getElementById?.(id), 4200)).join(' ').trim();
    const accessibleLabels = [node.getAttribute('aria-label'), referencedLabel('aria-labelledby'),
      referencedLabel('aria-describedby'), node.getAttribute('title')];
    const accessibleLabel = accessibleLabels.find((label) => label && clockSuffix.test(label.trim()))?.trim() || '';
    const accessibleClock = accessibleLabel.match(clockSuffix);
    let clockText = oldTime || text(tailClock, 80) || accessibleClock?.[0].trim() || '';
    let body = !bodyNode && clockText && original !== clockText && original.endsWith(clockText) ?
      original.slice(0, -clockText.length).trimEnd() : original;
    if (!bodyNode && body) {
      const bodyParts = body.split(/\n+/).map((s) => s.trim()).filter(Boolean);
      while (bodyParts.length > 0) {
        const tail = bodyParts[bodyParts.length - 1];
        if (STATUS_ONLY_MSG_RE.test(tail)) {
          const tm = tail.match(clockSuffix);
          if (!clockText && tm) clockText = tm[0].trim();
          bodyParts.pop();
        } else if (clockLabel.test(tail)) {
          if (!clockText) clockText = tail;
          bodyParts.pop();
        } else {
          break;
        }
      }
      body = bodyParts.join('\n').trim();
    }
    const time = clockText && currentDate ? currentDate + ' ' + clockText : clockText;
    if (!mediaImg && !sharedStatusHref && !hasVideo) {
      if (!body || PLACEHOLDER_MSG_RE.test(body) || STATUS_ONLY_MSG_RE.test(body) ||
          SYSTEM_BANNER_RE.test(body) || DATE_ONLY_RE.test(body)) {
        continue;
      }
    }
    if (!body) {
      if (hasVideo) body = '[视频]';
      else if (mediaImg) body = '[图片]';
      else if (sharedStatusHref) body = '[分享了一条推文]';
    }
    const prefix = accessibleClock ? accessibleLabel.slice(0, accessibleClock.index).trim() : '';
    const normalizedBody = body.replace(/\s+/g, ' ');
    const namedByLabel = prefix && prefix.length <= 150 && !prefix.includes('\n') &&
      !normalizedBody.includes(prefix) && !prefix.includes(normalizedBody) ? prefix : '';
    const self = fromSelf(node, bodyNode);
    const outgoing = self ?? /^(?:我|你|you)$/i.test(namedByLabel);
    if (outgoing) senderInGroup = '';
    const rawSender = senderNode?.getAttribute('data-sender-name') || oldSender || labels.sender || namedByLabel || senderInGroup;
    const sender = BOGUS_CHAT_TITLE_RE.test(rawSender) ? '' : rawSender;
    if (!outgoing) senderInGroup = sender;
    const xchatMid = extractXChatMessageId(node);
    const rawMid = cleanId(node.getAttribute('data-message-id') || node.getAttribute('data-id') || '');
    const baseId = rawMid && /^\d{1,24}$/.test(rawMid) ? rawMid :
      (xchatMid ? ('m:' + xchatMid) : ('m:' + (rawMid || hash([oldSender, oldTime, original || mediaImg || sharedStatusHref].join('\n')))));
    let id = baseId;
    if (seen.has(id)) {
      if ((rawMid && /^\d{1,24}$/.test(rawMid)) || xchatMid) continue;
      let dup = 2;
      while (seen.has(baseId + '#' + dup)) dup++;
      id = baseId + '#' + dup;
    }
    seen.add(id);
    const reactions = extractXChatReactions(node, bodyNode);
    page.messages.push({ id, xchatId: xchatMid, title: sender, text: body, time, avatar: messageAvatar(node, bodyNode),
      mediaUrl: mediaImg, sharedTweetPath: sharedStatusHref, reactions, path: '', kind: 'message', outgoing });
  }
  page.messages = page.messages.slice(-150);
  page.empty = !page.rows.length && !!root.querySelector('[data-testid="emptyState"], [data-testid="empty_state_header_text"]');
  return page;
})(typeof qyxNotificationCategory === 'string' ? '' : (typeof qyxInboxOpenKey === 'string' ? qyxInboxOpenKey : ''),
  typeof qyxNotificationCategory === 'string' ? qyxNotificationCategory : '')

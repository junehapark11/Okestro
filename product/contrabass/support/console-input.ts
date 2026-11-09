import type { Page } from '@playwright/test';

// CDP timestamp는 DOM KeyboardEvent.timeStamp에도 전달된다. 실제 키는 이 표식이 없으므로
// isTrusted(자동화 키도 true)나 짧은 시간 동안 차단을 푸는 방식으로 구분하지 않는다.
const AUTOMATION_KEY_TIME_OFFSET_MS = Date.UTC(2100, 0, 1) - Date.now();
const guardedPages = new WeakMap<Page, Promise<void>>();
const modifiers: Record<string, number> = { Alt: 1, Control: 2, Meta: 4, Shift: 8 };
const punctuation = [
  ['Backquote', '`', '~', 192], ['Minus', '-', '_', 189], ['Equal', '=', '+', 187],
  ['BracketLeft', '[', '{', 219], ['BracketRight', ']', '}', 221],
  ['Backslash', '\\', '|', 220], ['Semicolon', ';', ':', 186],
  ['Quote', "'", '"', 222], ['Comma', ',', '<', 188],
  ['Period', '.', '>', 190], ['Slash', '/', '?', 191],
] as const;
const special: Record<string, number> = {
  Enter: 13, Tab: 9, Backspace: 8, Escape: 27, Delete: 46,
  ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40,
  Home: 36, End: 35, PageUp: 33, PageDown: 34, Insert: 45,
};

function describeKey(value: string, shift: boolean): { key: string; code: string; windowsVirtualKeyCode: number; location?: number } {
  const modifier = /^(Control|Shift|Alt|Meta)(Left|Right)?$/.exec(value);
  if (modifier) return {
    key: modifier[1], code: `${modifier[1]}${modifier[2] ?? 'Left'}`,
    windowsVirtualKeyCode: { Control: 17, Shift: 16, Alt: 18, Meta: 91 }[modifier[1]]!,
    location: modifier[2] === 'Right' ? 2 : 1,
  };
  if (value in special) return { key: value, code: value, windowsVirtualKeyCode: special[value] };
  if (value === ' ' || value === 'Space') return { key: ' ', code: 'Space', windowsVirtualKeyCode: 32 };
  const letter = /^Key([A-Z])$/.exec(value);
  if (letter || /^[a-zA-Z]$/.test(value)) {
    const upper = (letter?.[1] ?? value).toUpperCase();
    return { key: shift ? upper : letter ? upper.toLowerCase() : value, code: `Key${upper}`, windowsVirtualKeyCode: upper.charCodeAt(0) };
  }
  const digit = /^Digit([0-9])$/.exec(value);
  if (digit || /^[0-9]$/.test(value)) {
    const number = digit?.[1] ?? value;
    return { key: shift ? ')!@#$%^&*('[Number(number)] : number, code: `Digit${number}`, windowsVirtualKeyCode: number.charCodeAt(0) };
  }
  const entry = punctuation.find(([code, plain, shifted]) => value === code || value === plain || value === shifted);
  if (entry) return { key: shift ? entry[2] : value === entry[0] ? entry[1] : value, code: entry[0], windowsVirtualKeyCode: entry[3] };
  throw new Error(`[웹콘솔 입력] 지원하지 않는 키입니다: ${value}`);
}

/** 콘솔 탭이 닫힐 때까지 실제 사용자 키를 차단하고 자동화 키만 전달한다(Chromium). */
export function protectGuestConsoleInput(page: Page): Promise<void> {
  const existing = guardedPages.get(page);
  if (existing) return existing;
  const installation = installGuestConsoleInputGuard(page);
  guardedPages.set(page, installation);
  return installation;
}

async function installGuestConsoleInputGuard(page: Page): Promise<void> {
  const client = await page.context().newCDPSession(page);
  const install = (timeOffset: number) => {
    const state = window as Window & { __contrabassConsoleInputGuard?: boolean };
    if (state.__contrabassConsoleInputGuard) return;
    state.__contrabassConsoleInputGuard = true;
    const block = (event: Event) => {
      if (event instanceof KeyboardEvent
        && Math.abs(event.timeStamp + performance.timeOrigin - Date.now() - timeOffset) < 30_000) return;
      event.preventDefault();
      event.stopImmediatePropagation();
    };
    for (const type of ['keydown', 'keypress', 'keyup', 'paste', 'drop', 'compositionstart', 'compositionupdate', 'compositionend']) {
      window.addEventListener(type, block, { capture: true, passive: false });
    }
    const showNotice = () => {
      if (document.getElementById('contrabass-console-input-guard')) return;
      const notice = document.createElement('div');
      notice.id = 'contrabass-console-input-guard';
      notice.textContent = '웹콘솔 자동화 진행 중 · 사용자 키보드 입력이 차단됩니다.';
      notice.setAttribute('role', 'status');
      notice.style.cssText = 'position:fixed;top:38px;right:12px;z-index:2147483647;padding:8px 12px;background:#17202ae6;color:#fff;font:14px sans-serif;border-radius:6px;pointer-events:none';
      document.body.appendChild(notice);
    };
    if (document.body) showNotice();
    else document.addEventListener('DOMContentLoaded', showNotice, { once: true });
  };
  await page.addInitScript(install, AUTOMATION_KEY_TIME_OFFSET_MS);
  await page.evaluate(install, AUTOMATION_KEY_TIME_OFFSET_MS);

  const held = new Set<string>();
  const mask = () => [...held].reduce((value, key) => value | (modifiers[key.replace(/Left|Right$/, '')] ?? 0), 0);
  const down = async (value: string) => {
    const description = describeKey(value, Boolean(mask() & modifiers.Shift));
    const autoRepeat = held.has(value);
    held.add(value);
    const text = mask() & (modifiers.Control | modifiers.Alt | modifiers.Meta)
      ? '' : description.key === 'Enter' ? '\r' : description.key.length === 1 ? description.key : '';
    await client.send('Input.dispatchKeyEvent', {
      ...description, type: text ? 'keyDown' : 'rawKeyDown', text, unmodifiedText: text,
      modifiers: mask(), autoRepeat, timestamp: (Date.now() + AUTOMATION_KEY_TIME_OFFSET_MS) / 1000,
    });
  };
  const up = async (value: string) => {
    const description = describeKey(value, Boolean(mask() & modifiers.Shift));
    held.delete(value);
    await client.send('Input.dispatchKeyEvent', {
      ...description, type: 'keyUp', modifiers: mask(), timestamp: (Date.now() + AUTOMATION_KEY_TIME_OFFSET_MS) / 1000,
    });
  };
  const press = async (value: string, options?: { delay?: number }) => {
    const keys = value === '+' ? ['+'] : value.split('+');
    const pressed: string[] = [];
    try {
      for (const key of keys) {
        await down(key);
        pressed.push(key);
      }
      if (options?.delay) await page.waitForTimeout(options.delay);
    } finally {
      for (const key of pressed.reverse()) await up(key);
    }
  };
  const type = async (text: string, options?: { delay?: number }) => {
    for (const character of text) {
      let key = character === '\n' || character === '\r' ? 'Enter' : character === '\t' ? 'Tab' : character;
      const shifted = punctuation.find(entry => entry[2] === character);
      if (shifted) key = `Shift+${shifted[0]}`;
      else if (/[A-Z]/.test(character)) key = `Shift+Key${character}`;
      else if (')!@#$%^&*('.includes(character)) key = `Shift+Digit${')!@#$%^&*('.indexOf(character)}`;
      await press(key, options);
    }
  };
  // 기존 호출부는 page.keyboard를 그대로 쓴다. 포털 탭에는 적용하지 않는다.
  Object.assign(page.keyboard, { press, type, down, up, insertText: type });
}

const fs = require('fs');
const os = require('os');
const path = require('path');
const { chromium } = require('playwright');

const MIN_SCREENSHOT_BYTES = 3000;
const root = process.env.UI_TEST_ROOT;

function writeLines(stream, lines) {
  stream.write(`${lines.join('\n')}\n`);
}

const OS_NAME = {
  rhel: 'RHEL',
  rocky: 'Rocky Linux',
  ubuntu: 'Ubuntu',
  sles: 'SLES',
  sles_sap: 'SLES',
};

function osReleaseValue(text, key) {
  const match = text.match(new RegExp(`^${key}=(.*)$`, 'm'));
  if (!match) {
    return '';
  }
  return match[1].trim().replace(/^"|"$/g, '');
}

function describeOs() {
  const arch = typeof os.machine === 'function'
    ? os.machine()
    : process.arch;
  let release = '';
  try {
    release = fs.readFileSync('/etc/os-release', 'utf8');
  } catch {
    return `Linux (${arch})`;
  }

  const id = osReleaseValue(release, 'ID');
  const version = osReleaseValue(release, 'VERSION_ID');
  const name = OS_NAME[id] || osReleaseValue(release, 'NAME') || 'Linux';
  const label = version ? `${name} ${version}` : name;
  return `${label} (${arch})`;
}

function reportOk(noSandbox) {
  writeLines(process.stdout, [
    '✓ 실행 환경 점검 완료',
    `  OS         : ${describeOs()}`,
    '  Browser    : Chromium',
    '  Screenshot : var/self-check.png',
    `  Sandbox    : ${noSandbox ? '미사용' : '사용'}`,
  ]);
}

function reportFail(message) {
  writeLines(process.stderr, [
    '✗ 실행 환경 점검 실패',
    `  Error : ${message}`,
  ]);
}

if (!root) {
  reportFail('실행 경로를 찾을 수 없습니다. ./run 으로 실행하세요.');
  process.exit(1);
}

const out = path.join(root, 'var', 'self-check.png');

function mark(noSandbox) {
  const on = path.join(root, 'var', 'sandbox-ok');
  const off = path.join(root, 'var', 'no-sandbox');
  fs.mkdirSync(path.join(root, 'var'), { recursive: true });
  if (noSandbox) {
    fs.writeFileSync(off, '1\n');
    fs.rmSync(on, { force: true });
    return;
  }
  fs.writeFileSync(on, '1\n');
  fs.rmSync(off, { force: true });
}

async function launch(noSandbox) {
  return chromium.launch({
    headless: true,
    args: [
      '--disable-dev-shm-usage',
      '--disable-gpu',
      ...(noSandbox ? ['--no-sandbox', '--disable-setuid-sandbox'] : []),
    ],
  });
}

(async () => {
  let noSandbox = process.env.PW_NO_SANDBOX === '1';
  let browser;

  try {
    browser = await launch(noSandbox);
  } catch {
    if (noSandbox) {
      throw new Error('Chromium 실행 실패 (샌드박스 없이 재시도 실패)');
    }
    writeLines(process.stderr, [
      '⚠ 샌드박스 실행 실패 — 샌드박스 없이 재시도합니다.',
      '',
    ]);
    noSandbox = true;
    try {
      browser = await launch(true);
    } catch {
      throw new Error('Chromium 실행 실패 (샌드박스 없이 재시도 실패)');
    }
  }

  const page = await browser.newPage({
    viewport: { width: 1280, height: 720 },
  });
  await page.setContent(
    '<body style="margin:0;background:#fff"><h1 style="font-family:sans-serif;font-size:64px">가나다 Playwright</h1></body>',
  );
  await page.screenshot({ path: out });
  await browser.close();

  const size = fs.statSync(out).size;
  if (size < MIN_SCREENSHOT_BYTES) {
    throw new Error(
      `스크린샷 크기가 기준값보다 작습니다. (${size} / ${MIN_SCREENSHOT_BYTES} bytes)`,
    );
  }

  mark(noSandbox);
  reportOk(noSandbox);
})().catch((error) => {
  const message = error instanceof Error
    ? error.message
    : String(error);
  reportFail(message);
  process.exit(1);
});

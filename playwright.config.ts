import 'dotenv/config';
import { defineConfig } from '@playwright/test';

import { normalizePortalBaseUrl } from './common/env/env-config.mjs';
import { ensureRunStamp } from './common/reporting/paths';

const portalBaseUrl = normalizePortalBaseUrl(process.env.BASE_URL ?? '');
if (portalBaseUrl) {
  process.env.BASE_URL = portalBaseUrl;
}

ensureRunStamp();

const now = new Date();
const runId = process.env.PW_RUN_ID || [
  now.getFullYear(),
  String(now.getMonth() + 1).padStart(2, '0'),
  String(now.getDate()).padStart(2, '0'),
  '-',
  String(now.getHours()).padStart(2, '0'),
  String(now.getMinutes()).padStart(2, '0'),
  String(now.getSeconds()).padStart(2, '0'),
  '-',
  process.pid,
].join('');

/*
 * 패키지 실행기(packaging/launcher/ui-test)가 PW_HEADLESS=1 을 넣습니다.
 * 개발 PC에서는 변수가 없으므로 기존처럼 창을 띄웁니다.
 */
const serverMode = process.env.PW_HEADLESS === '1';
const slowMo = Number(process.env.PW_SLOW_MO ?? (serverMode ? 0 : 250));
const proxyServer = process.env.PW_PROXY_SERVER || '';
const launchArgs = serverMode
  ? [
      '--disable-dev-shm-usage',
      '--disable-gpu',
      ...(process.env.PW_NO_SANDBOX === '1'
        ? ['--no-sandbox', '--disable-setuid-sandbox']
        : []),
    ]
  : [];
if (proxyServer) {
  // Playwright 가 넣는 규칙은 따옴표 때문에 Chromium 이 해석하지 못합니다.
  launchArgs.push('--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1');
}
const launchOptions = {
  headless: serverMode,
  slowMo,
  args: launchArgs,
  /*
   * 프록시가 127.0.0.1 이면 루프백까지 프록시로 보내지 않습니다.
   * 그러면 브라우저가 자기 터널로 다시 들어가다 닫힙니다.
   * socks5 이름 해석은 Playwright 가 처리합니다.
   */
  ...(proxyServer
    ? { proxy: { server: proxyServer, bypass: '127.0.0.1,localhost' } }
    : {}),
};

export default defineConfig({
  testDir: './product',
  /*
   * 실패 스크린샷/트레이스/임시 영상용.
   * 시나리오 산출물(report/run/viola/…)과 섞이지 않게 .playwright 아래로 둡니다.
   */
  outputDir: `./.playwright/test-results/${runId}`,
  globalSetup: require.resolve('./common/login/global-setup'),
  globalTeardown: require.resolve('./common/reporting/product-report/merge-module'),

  reporter: [
    ['list'],
    ['./common/logging/failure-summary-reporter.ts'],
    ['./common/logging/contrabass-run-log.ts'],
  ],

  use: {
    baseURL: portalBaseUrl || process.env.BASE_URL,
    ignoreHTTPSErrors: true,
    storageState: './.playwright/auth/user.json',

    /*
     * 개발 PC와 고객사 패키지 모두 1920x1080 으로 고정합니다.
     */
    viewport: { width: 1920, height: 1080 },

    /*
     * 영상도 뷰포트와 같은 1920x1080 으로 저장합니다.
     */
    video: {
      mode: 'on',
      size: {
        width: 1920,
        height: 1080,
      },
    },

    screenshot: 'only-on-failure',
    trace: 'on-first-retry',
  },

  projects: [
    {
      name: 'chromium',
      testDir: '.',
      testMatch: ['product/**/*.spec.ts', 'common/login/login.spec.ts'],
      testIgnore: [
        '**/node_modules/**',
        '**/contrabass/**/*.spec.ts',
        '**/report/**',
      ],

      use: {
        launchOptions,
      },
    },
    {
      name: 'contrabass-chromium',

      testMatch: '**/contrabass/**/*.spec.ts',

      use: {
        locale: 'ko-KR',
        /*
         * 상위 storageState(user.json)를 물려받지 않는다.
         * Contrabass는 워커가 연 탭에서 한 번 로그인한다.
         */
        storageState: { cookies: [], origins: [] },
        trace: 'retain-on-failure',
        /*
         * click/innerText 등 시간을 따로 주지 않은 동작의 최대 대기 시간.
         * 기본값(0)은 무제한이라 팝업·오버레이에 가려지면 시나리오가 끝없이 멈춥니다.
         */
        actionTimeout: 60_000,
        launchOptions,
      },
    },
  ],
});

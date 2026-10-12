import 'dotenv/config';
import { defineConfig } from '@playwright/test';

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

const browserLaunchOptions = {
  headless: false,
  slowMo: 500,
  args: ['--start-maximized'],
};

export default defineConfig({
  testDir: './product',
  outputDir: `./report/test-results/${runId}`,
  globalSetup: require.resolve('./common/global-setup'),
  globalTeardown: require.resolve('./common/report/merge-contrabass-create-teardown'),

  reporter: [
    ['list'],
    [
      'html',
      {
        open: 'never',
        outputFolder: `./report/product-report/${runId}`,
      },
    ],
    ['./common/report/failure-summary-reporter.ts'],
  ],

  use: {
    baseURL: process.env.BASE_URL,
    ignoreHTTPSErrors: true,
    storageState: './.playwright/auth/user.json',

    /*
     * 창을 최대화해서 쓰기 위해 viewport 고정을 끕니다.
     * null이 아니면 --start-maximized가 무시됩니다.
     */
    viewport: null,

    /*
     * viewport가 null이면 영상 크기 기본값이 800x450이라
     * 별도로 지정합니다. 화면 내용은 이 크기에 맞춰 축소됩니다.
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
        launchOptions: browserLaunchOptions,
      },
    },
    {
      name: 'contrabass-chromium',

      testMatch: '**/contrabass/**/*.spec.ts',

      use: {
        locale: 'ko-KR',
        storageState: './.playwright/auth/contrabass.json',
        trace: 'retain-on-failure',
        /*
         * click/innerText 등 시간을 따로 주지 않은 동작의 최대 대기 시간.
         * 기본값(0)은 무제한이라 팝업·오버레이에 가려지면 시나리오가 끝없이 멈춥니다.
         */
        actionTimeout: 60_000,
        // Cinder는 상태 확인과 콘솔 입력 지연을 따로 두므로 브라우저 slowMo는 적용하지 않는다.
        launchOptions: {
          ...browserLaunchOptions,
          slowMo: 0,
        },
      },
    },
  ],
});

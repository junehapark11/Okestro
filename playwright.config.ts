import 'dotenv/config';
import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: './product',
  outputDir: './report/test-results',
  globalSetup: require.resolve('./common/global-setup'),

  reporter: [
    [
      'html',
      {
        open: 'never',
        outputFolder: './report/product-report',
      },
    ],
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

      use: {
        launchOptions: {
          headless: false,
          slowMo: 500,
          args: ['--start-maximized'],
        },
      },
    },
  ],
});
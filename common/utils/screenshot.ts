import type {
  Locator,
  Page,
  TestInfo,
} from '@playwright/test';

import { mkdir } from 'node:fs/promises';
import {
  dirname,
  join,
  normalize,
} from 'node:path';

interface ScreenshotOptions {
  mask?: Locator[];
  fullPage?: boolean;
}

export function reportArtifactPath(//screenshot 저장 경로 설정
  testFile: string,
  fileName: string,
) {
  const normalized = testFile.replaceAll(
    '\\',
    '/',
  );
  const contrabassMatch = normalized.match(
    /^(.*)\/product\/(contrabass)\/(create|delete)\/([^/]+)\/([^/]+)\.spec\.ts$/,
  );
  const match = normalized.match(
    /^(.*)\/product\/([^/]+)\/([^/]+)\//,
  );
  const segments = contrabassMatch
    ? [
        contrabassMatch[2],
        contrabassMatch[3],
        contrabassMatch[4],
        contrabassMatch[5].replace(/^\d+_/, ''),
      ]
    : match
      ? [match[2], match[3]]
      : ['screenshots'];

  /*
   * 실행 중인 스펙 파일 위치에서 프로젝트 루트를 읽습니다.
   * 다른 경로에서 실행해도 같은 곳에 모입니다.
   */
  const rootMatch = contrabassMatch ?? match;
  const rootDir = rootMatch?.[1]
    ? normalize(rootMatch[1])
    : process.cwd();

  return join(
    rootDir,
    'report',
    ...segments,
    fileName,
  );
}

function screenshotOutputPath(
  testFile: string,
  name: string,
) {
  return reportArtifactPath(
    testFile,
    `${name}.png`,
  );
}

export async function saveScenarioVideo(
  page: Page,
  testFile: string,
) {
  const video = page.video();

  if (!video) {
    return;
  }

  const videoPath = reportArtifactPath(
    testFile,
    'video.webm',
  );

  await mkdir(dirname(videoPath), {
    recursive: true,
  });

  if (!page.isClosed()) {
    await page.close();
  }

  await video.saveAs(videoPath);
  await video.delete();

  console.log(`\n영상 저장: ${videoPath}\n`);
}

export async function takeScreenshot(
  page: Page,
  testInfo: TestInfo,
  name: string,
  options: ScreenshotOptions = {},
) {
  const {
    mask = [],
    fullPage = true,
  } = options;

  const screenshotPath = screenshotOutputPath(
    testInfo.file,
    name,
  );

  await mkdir(dirname(screenshotPath), {
    recursive: true,
  });

  await page.screenshot({
    path: screenshotPath,
    fullPage,
    mask,
    maskColor: '#000000',
    animations: 'disabled',
  });

  console.log(`\n스크린샷 저장: ${screenshotPath}\n`);
}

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

const SCREENSHOT_VIEWPORT_OVERLAP_RATIO = 0.15;
const MAX_SCROLLED_SCREENSHOTS = 100;

type PageScrollMetrics = {
  clientHeight: number;
  scrollHeight: number;
  scrollTop: number;
};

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

  return screenshotPath;
}

/**
 * 긴 조회 결과를 위에서 아래까지 스크롤하며 viewport 단위로 저장한다.
 * 고정 헤더 아래 내용이 누락되지 않도록 인접 이미지 사이에 일부 영역을 겹친다.
 */
export async function captureScrolledPage(
  page: Page,
  testInfo: TestInfo,
  name: string,
  scrollContent?: Locator,
): Promise<void> {
  const updateScrollPosition = async (
    requestedScrollTop: number | null,
  ): Promise<PageScrollMetrics> => {
    if (!scrollContent) {
      return page.evaluate(scrollTop => {
        const scrollingElement = document.scrollingElement ?? document.documentElement;
        if (scrollTop !== null) scrollingElement.scrollTop = scrollTop;
        return {
          clientHeight: scrollingElement.clientHeight,
          scrollHeight: scrollingElement.scrollHeight,
          scrollTop: scrollingElement.scrollTop,
        };
      }, requestedScrollTop);
    }

    return scrollContent.evaluateAll((elements, scrollTop) => {
      const firstContent = elements[0];
      const lastContent = elements.at(-1);
      let candidate = lastContent?.parentElement ?? null;

      while (candidate) {
        const overflowY = window.getComputedStyle(candidate).overflowY;
        const containsAllContent = firstContent ? candidate.contains(firstContent) : true;
        const isScrollable = /(auto|scroll|overlay)/.test(overflowY)
          && candidate.scrollHeight > candidate.clientHeight;
        if (containsAllContent && isScrollable) break;
        candidate = candidate.parentElement;
      }

      const scrollingElement = candidate
        ?? document.scrollingElement
        ?? document.documentElement;
      if (scrollTop !== null) scrollingElement.scrollTop = scrollTop;
      return {
        clientHeight: scrollingElement.clientHeight,
        scrollHeight: scrollingElement.scrollHeight,
        scrollTop: scrollingElement.scrollTop,
      };
    }, requestedScrollTop);
  };

  await updateScrollPosition(0);

  for (let part = 1; part <= MAX_SCROLLED_SCREENSHOTS; part += 1) {
    const screenshotName = `${name}-${String(part).padStart(2, '0')}`;
    const screenshotPath = await takeScreenshot(page, testInfo, screenshotName, {
      fullPage: false,
    });

    await testInfo.attach(`evidence-${screenshotName}`, {
      path: screenshotPath,
      contentType: 'image/png',
    });

    const metrics = await updateScrollPosition(null);
    const bottomReached = metrics.scrollTop + metrics.clientHeight >= metrics.scrollHeight - 1;
    if (bottomReached) return;

    const viewportStep = Math.max(
      Math.floor(metrics.clientHeight * (1 - SCREENSHOT_VIEWPORT_OVERLAP_RATIO)),
      1,
    );
    const nextScrollTop = Math.min(
      metrics.scrollTop + viewportStep,
      metrics.scrollHeight - metrics.clientHeight,
    );
    await updateScrollPosition(nextScrollTop);
  }

  throw new Error(
    `스크롤 증적이 ${MAX_SCROLLED_SCREENSHOTS}장을 초과했습니다. 결과 화면의 높이를 확인해 주세요.`,
  );
}

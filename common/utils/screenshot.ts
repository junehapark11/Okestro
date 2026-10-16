import type {
  Locator,
  Page,
  TestInfo,
  Video,
} from '@playwright/test';

import { mkdir } from 'node:fs/promises';
import {
  dirname,
  join,
} from 'node:path';

import { scenarioReportDir } from '../report/paths';
import { artifact, noteVideo } from '../log/contrabass-run-log';
import { recordEvidence } from '../log/log';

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

export function reportArtifactPath(
  testFile: string,
  fileName: string,
) {
  return join(
    scenarioReportDir(testFile),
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

const pendingScenarioVideos: Promise<void>[] = [];
const queuedSharedVideos = new WeakSet<Video>();

async function persistScenarioVideoFile(
  video: Video,
  videoPath: string,
) {
  await mkdir(dirname(videoPath), {
    recursive: true,
  });
  await video.saveAs(videoPath);
  await video.delete();
  if (!noteVideo(videoPath)) {
    console.log(`\n영상 저장: ${videoPath}\n`);
  }
}

async function persistScenarioVideo(
  video: Video,
  testFile: string,
) {
  await persistScenarioVideoFile(
    video,
    reportArtifactPath(testFile, 'video.webm'),
  );
}

/*
 * 페이지를 닫지 않는다. saveAs는 페이지가 닫힌 뒤에 파일을 확정하므로
 * 저장은 큐에 넣고, 워커가 끝날 때 flushScenarioVideos가 기다린다.
 */
export function saveScenarioVideo(
  page: Page,
  testFile: string,
) {
  const video = page.video();

  if (!video) {
    return;
  }

  pendingScenarioVideos.push(
    persistScenarioVideo(video, testFile).catch(error => {
      console.error('[영상] 저장 실패:', error);
    }),
  );
}

/*
 * 한 탭을 스위트 끝까지 쓰는 경우 영상은 페이지가 닫힐 때 하나다.
 * 시나리오 폴더에 video.webm 하나로 남긴다.
 */
export function queueSharedScenarioVideo(
  page: Page,
  testFile: string,
) {
  const video = page.video();

  if (!video || queuedSharedVideos.has(video)) {
    return;
  }

  queuedSharedVideos.add(video);
  const videoPath = reportArtifactPath(
    testFile,
    'video.webm',
  );
  pendingScenarioVideos.push(
    persistScenarioVideoFile(video, videoPath).catch(error => {
      console.error('[영상] 저장 실패:', error);
    }),
  );
}

export async function flushScenarioVideos() {
  while (pendingScenarioVideos.length > 0) {
    const batch = pendingScenarioVideos.splice(0);
    await Promise.all(batch);
  }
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

  if (!artifact('screenshot', screenshotPath)) {
    recordEvidence('screenshot', screenshotPath);
  }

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

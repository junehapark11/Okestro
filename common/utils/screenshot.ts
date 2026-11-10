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

import { currentTcId } from './current-tc';
import { scenarioReportDir } from '../reporting/paths';
import { writeSavedArtifact } from '../logging/test-log';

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

/*
 * 증적 파일명은 TC ID로 시작해야 통합 결과서가 TC와 이미지를 이어 붙일 수 있습니다.
 * (reporting/integration/evidence-images.mjs 의 TC_IN_NAME 규칙과 같은 모양)
 * 호출부가 이미 TC ID로 시작하는 이름을 넘겼으면 그대로 씁니다.
 */
const TC_ID_PREFIX = /^(INT[-_][A-Z0-9]+[-_]\d+)(?=[-_.]|$)/i;

function normalizeTcId(
  tcId: string,
) {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

function evidenceFileName(
  name: string,
  tcId: string,
) {
  const normalized = normalizeTcId(tcId);

  if (!normalized) return name;

  const existing = name.match(TC_ID_PREFIX)?.[1];

  if (existing && normalizeTcId(existing) === normalized) return name;

  return `${normalized}-${name}`;
}

function screenshotOutputPath(
  testFile: string,
  name: string,
  tcId: string,
) {
  return reportArtifactPath(
    testFile,
    `${evidenceFileName(name, tcId)}.png`,
  );
}

const pendingScenarioVideos: Promise<void>[] = [];
const queuedSharedVideos = new WeakSet<Video>();
const persistedScenarioVideos = new WeakSet<Video>();

function isDisposedVideoError(
  error: unknown,
): boolean {
  return error instanceof Error
    && /disposed more than once/i.test(error.message);
}

/*
 * context.close() 뒤 saveAs만으로도 녹화본은 확정된다.
 * delete()는 temp 파일 정리용인데, close 시 artifact가 이미 dispose되면 실패한다.
 */
async function deleteScenarioVideoIfNeeded(
  video: Video,
) {
  try {
    await video.delete();
  } catch (error) {
    if (isDisposedVideoError(error)) {
      return;
    }
    throw error;
  }
}

async function persistScenarioVideoFile(
  video: Video,
  videoPath: string,
) {
  if (persistedScenarioVideos.has(video)) {
    return;
  }
  persistedScenarioVideos.add(video);

  await mkdir(dirname(videoPath), {
    recursive: true,
  });
  await video.saveAs(videoPath);
  writeSavedArtifact('영상', 'video', videoPath);
  await deleteScenarioVideoIfNeeded(video);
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
    currentTcId(testInfo),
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

  writeSavedArtifact('증적', 'screenshot', screenshotPath);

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

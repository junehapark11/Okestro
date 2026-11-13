import {
  expect,
  type Locator,
  type Page,
  type Request,
  type Response,
  type TestInfo,
} from '@playwright/test';
import { basename, extname } from 'node:path';
import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import { saveIdsEnv } from '../../support/env';
import {
  assertContrabassResponse,
  waitForContrabassReady,
  waitForContrabassListReady,
} from '../../ui/screen';
import { clickListCreate, waitForCreateSurface, clickCreateSubmitInSurface } from '../../ui/form';
import {
  IMAGE_LIST_API_PATH,
  IMAGE_UPLOAD_TIMEOUT_MS,
  IMAGE_TERMINAL_FAILURE_STATUSES,
  type ContrabassImageRecord,
  ImageUploadTerminalError,
  captureImageApiHeaders,
  imageRecord,
  waitForImageApiActive,
  refreshAndFindActiveImage,
} from '../../support/image';

export type ImageUploadOptions = {
  filePath: string;
  imageName: string;
  /** 생성한 이미지 이름을 저장할 ids.env 키 */
  idsKey: string;
  projectName: string;
  os: string;
  osVersion: string;
  minDisk: string;
  minRam: string;
  diskFormat: string;
};
const IMAGE_UPLOAD_GUARD_ID = 'contrabass-image-upload-guard';

function imageFormItem(
  surface: Locator,
  label: RegExp,
): Locator {
  return surface.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
}

async function fillImageField(
  surface: Locator,
  labels: RegExp[],
  value: string,
): Promise<void> {
  for (const label of labels) {
    const direct = surface.getByLabel(label).first();
    if (await direct.isVisible().catch(() => false)) {
      await direct.fill(value);
      return;
    }

    const item = imageFormItem(surface, label);
    const input = item.locator('input:not([type="file"]), textarea').first();
    if (await input.isVisible().catch(() => false)) {
      await input.fill(value);
      return;
    }
  }

  throw new Error(`이미지 업로드 입력 필드를 찾을 수 없습니다: ${labels.map(label => label.toString()).join(', ')}`);
}

async function selectImageOption(
  surface: Locator,
  labels: RegExp[],
  option: string | RegExp,
): Promise<void> {
  const page = surface.page();
  for (const label of labels) {
    const direct = surface.getByRole('combobox', { name: label }).first();
    const item = imageFormItem(surface, label);
    const fallback = item.getByRole('combobox').first()
      .or(item.locator('.ant-select-selector').first())
      .first();
    const combobox = await direct.isVisible().catch(() => false)
      ? direct
      : fallback;

    if (!await combobox.isVisible().catch(() => false)) continue;
    await combobox.click();

    const roleOption = page.getByRole('option', { name: option }).first();
    if (await roleOption.isVisible().catch(() => false)) {
      await roleOption.click();
      return;
    }

    const textOption = page.locator('.ant-select-dropdown:visible .ant-select-item-option')
      .filter({ hasText: option })
      .first();
    if (await textOption.isVisible().catch(() => false)) {
      await textOption.click();
      return;
    }

    const visibleText = page.locator('.ant-select-dropdown:visible')
      .getByText(option, { exact: typeof option === 'string' })
      .first();
    await expect(visibleText).toBeVisible({ timeout: 10_000 });
    await visibleText.click();
    return;
  }

  throw new Error(`이미지 업로드 선택 필드를 찾을 수 없습니다: ${labels.map(label => label.toString()).join(', ')}`);
}

async function setImagePublicVisibility(surface: Locator): Promise<void> {
  const publicRadio = surface.getByRole('radio', { name: /공개|Public/i }).first();
  const publicLabel = surface.getByLabel(/공개|Public/i).first();
  const publicControl = await publicRadio.isVisible().catch(() => false)
    ? publicRadio
    : publicLabel;
  if (await publicControl.isVisible().catch(() => false)) {
    if (!await publicControl.isChecked().catch(() => false)) await publicControl.check();
    return;
  }

  await selectImageOption(surface, [/공유 범위|Visibility/i], /공개|Public/i);
}

async function disableImageProtection(surface: Locator): Promise<void> {
  const checkbox = surface.getByRole('checkbox', { name: /보호|Protected/i }).first();
  const switchControl = surface.getByRole('switch', { name: /보호|Protected/i }).first();
  const labelControl = surface.getByLabel(/보호|Protected/i).first();
  const protectedControl = await checkbox.isVisible().catch(() => false)
    ? checkbox
    : await switchControl.isVisible().catch(() => false)
      ? switchControl
      : labelControl;
  if (!await protectedControl.isVisible().catch(() => false)) return;

  const checked = await protectedControl.isChecked().catch(async () => (
    await protectedControl.getAttribute('aria-checked') === 'true'
  ));
  if (checked) await protectedControl.click();
}

function imageDiskFormat(filePath: string): string {
  switch (extname(filePath).slice(1).toLocaleLowerCase()) {
    case 'qcow2': return 'QCOW2';
    case 'img':
    case 'raw': return 'RAW';
    case 'iso': return 'ISO';
    case 'vmdk': return 'VMDK';
    case 'vhd':
    case 'vhdx': return 'VHD';
    default: throw new Error(`지원하지 않는 이미지 파일 형식입니다: ${basename(filePath)}`);
  }
}

async function installImageUploadGuard(page: Page): Promise<void> {
  await page.evaluate((guardId) => {
    if (document.getElementById(guardId) || !document.body) return;

    const guard = document.createElement('div');
    guard.id = guardId;
    guard.tabIndex = 0;
    guard.setAttribute('role', 'alert');
    Object.assign(guard.style, {
      position: 'fixed',
      inset: '0',
      zIndex: '2147483647',
      display: 'flex',
      alignItems: 'flex-start',
      justifyContent: 'center',
      paddingTop: '24px',
      background: 'rgba(15, 23, 42, 0.12)',
      cursor: 'wait',
    });

    const message = document.createElement('div');
    message.textContent = '이미지 업로드 중입니다. ACTIVE 상태가 될 때까지 페이지를 조작하지 마세요.';
    Object.assign(message.style, {
      padding: '12px 20px',
      borderRadius: '8px',
      background: '#111827',
      color: '#ffffff',
      fontSize: '14px',
      fontWeight: '600',
      boxShadow: '0 4px 16px rgba(0, 0, 0, 0.25)',
    });
    guard.append(message);

    const stopEvent = (event: Event) => {
      event.preventDefault();
      event.stopImmediatePropagation();
    };
    const stopKeyboard = (event: KeyboardEvent) => stopEvent(event);
    guard.addEventListener('click', stopEvent, true);
    guard.addEventListener('pointerdown', stopEvent, true);
    guard.addEventListener('mousedown', stopEvent, true);
    document.addEventListener('keydown', stopKeyboard, true);
    document.addEventListener('keypress', stopKeyboard, true);
    document.addEventListener('keyup', stopKeyboard, true);
    document.addEventListener('submit', stopEvent, true);
    document.body.append(guard);
    guard.focus();

    const windowWithCleanup = window as unknown as Record<string, unknown>;
    windowWithCleanup[`__${guardId}_cleanup`] = () => {
      document.removeEventListener('keydown', stopKeyboard, true);
      document.removeEventListener('keypress', stopKeyboard, true);
      document.removeEventListener('keyup', stopKeyboard, true);
      document.removeEventListener('submit', stopEvent, true);
      guard.remove();
      delete windowWithCleanup[`__${guardId}_cleanup`];
    };
  }, IMAGE_UPLOAD_GUARD_ID);
}

async function removeImageUploadGuard(page: Page): Promise<void> {
  await page.evaluate((guardId) => {
    const windowWithCleanup = window as unknown as Record<string, unknown>;
    const cleanup = windowWithCleanup[`__${guardId}_cleanup`];
    if (typeof cleanup === 'function') cleanup();
    document.getElementById(guardId)?.remove();
  }, IMAGE_UPLOAD_GUARD_ID).catch(() => undefined);
}

async function startImageUploadGuard(page: Page): Promise<() => Promise<void>> {
  let disposed = false;
  const applyGuard = () => {
    if (!disposed) void installImageUploadGuard(page).catch(() => undefined);
  };
  page.on('domcontentloaded', applyGuard);
  await installImageUploadGuard(page);

  return async () => {
    disposed = true;
    page.off('domcontentloaded', applyGuard);
    await removeImageUploadGuard(page);
  };
}

function imageUploadIdFromUrl(url: string): string | undefined {
  try {
    const pathParts = new URL(url).pathname.split('/');
    const fileIndex = pathParts.indexOf('file');
    return fileIndex > 0 ? pathParts[fileIndex - 1] : undefined;
  } catch {
    return undefined;
  }
}

function isImageFileUploadRequest(request: Request): boolean {
  try {
    return request.method() === 'PUT'
      && /^\/v1\/contrabass\/admin\/compute\/images\/[^/]+\/file$/.test(
        new URL(request.url()).pathname,
      );
  } catch {
    return false;
  }
}

/** 파일 PUT 응답과 requestfailed를 함께 기다려 취소·네트워크 실패를 즉시 보고한다. */
function waitForImageFileUploadResponse(
  page: Page,
  timeout: number,
): { promise: Promise<Response>; cancel: () => void } {
  let timer: ReturnType<typeof setTimeout> | undefined;
  let settled = false;
  let resolveWaiter!: (response: Response) => void;
  let rejectWaiter!: (error: Error) => void;

  const cleanup = () => {
    if (timer) clearTimeout(timer);
    page.off('response', onResponse);
    page.off('requestfailed', onRequestFailed);
  };
  const onResponse = (response: Response) => {
    if (settled || !isImageFileUploadRequest(response.request())) return;
    settled = true;
    cleanup();
    resolveWaiter(response);
  };
  const onRequestFailed = (request: Request) => {
    if (settled || !isImageFileUploadRequest(request)) return;
    settled = true;
    cleanup();
    rejectWaiter(new Error(
      `이미지 파일 업로드 요청이 실패했습니다: ${request.failure()?.errorText ?? '알 수 없는 네트워크 오류'}`,
    ));
  };

  const promise = new Promise<Response>((resolve, reject) => {
    resolveWaiter = resolve;
    rejectWaiter = reject;
  });
  // 클릭 전에 제출 버튼을 찾지 못하는 경우에도 취소된 waiter의 rejection을 소비한다.
  void promise.catch(() => undefined);
  page.on('response', onResponse);
  page.on('requestfailed', onRequestFailed);
  timer = setTimeout(() => {
    if (settled) return;
    settled = true;
    cleanup();
    rejectWaiter(new Error('이미지 파일 업로드가 30분 안에 완료되지 않았습니다.'));
  }, timeout);

  return {
    promise,
    cancel: () => {
      if (settled) return;
      settled = true;
      cleanup();
      rejectWaiter(new Error('이미지 파일 업로드 대기를 취소했습니다.'));
    },
  };
}

/** 이미지 생성 화면에서 파일과 메타데이터를 입력하고 ACTIVE 상태까지 검증한다. */
export async function createImageUpload(
  page: Page,
  testInfo: TestInfo,
  options: ImageUploadOptions,
): Promise<void> {
  const expectedFormat = imageDiskFormat(options.filePath);
  const selectedFormat = options.diskFormat || expectedFormat;
  if (expectedFormat !== selectedFormat) {
    throw new Error(`이미지 포맷이 파일 확장자와 일치하지 않습니다: ${expectedFormat} != ${selectedFormat}`);
  }

  const { listHeaders, surface } = await step(1, 2, '이미지 생성 폼 입력', async () => {
    const listHeaders = await captureImageApiHeaders(page, options.projectName);
    await clickListCreate(page);
    const surface = await waitForCreateSurface(page, /이미지 생성|Create Image/i);

    await fillImageField(surface, [/^이름$|이미지명|Image Name/i], options.imageName);
    const description = surface.getByPlaceholder(/설명/).first();
    if (await description.isVisible().catch(() => false)) await description.fill('BQA Test Image Upload');

    const projectItem = imageFormItem(surface, /소유 프로젝트|Project/i);
    const projectControl = projectItem.getByRole('combobox').first();
    if (await projectControl.isVisible().catch(() => false)
      && await projectControl.isEnabled().catch(() => false)) {
      await selectImageOption(surface, [/소유 프로젝트|Project/i], options.projectName);
    } else {
      await expect(projectItem).toContainText(options.projectName);
    }
    await selectImageOption(surface, [/^포맷|Disk Format/i], new RegExp(expectedFormat, 'i'));
    await selectImageOption(surface, [/^OS Version$|OS 버전|OS version/i], options.osVersion).catch(async () => {
      await fillImageField(surface, [/^OS Version$|OS 버전|OS version/i], options.osVersion);
    });
    await selectImageOption(surface, [/^OS(?! Version)|운영 체제|운영체제|Operating System/i], options.os).catch(async () => {
      await fillImageField(surface, [/^OS(?! Version)|운영 체제|운영체제|Operating System/i], options.os);
    });
    await fillImageField(surface, [/시스템 디스크 최솟값|최소 디스크|Min(?:imum)? Disk/i], options.minDisk);
    await fillImageField(surface, [/메모리 최솟값|최소 메모리|Min(?:imum)? (?:RAM|Memory)/i], options.minRam);

    await setImagePublicVisibility(surface);
    await disableImageProtection(surface);

    const fileInput = surface.locator('input[type="file"]').first();
    await expect(fileInput).toHaveCount(1, { timeout: 15_000 });
    await fileInput.setInputFiles(options.filePath);
    detail({ name: options.imageName, format: expectedFormat, project: options.projectName });
    return { listHeaders, surface };
  });

  await step(2, 2, '이미지 업로드 및 ACTIVE 확인', async () => {
    const metadataResponsePromise = page.waitForResponse(
      response => response.request().method() === 'POST'
        && new URL(response.url()).pathname === IMAGE_LIST_API_PATH,
      { timeout: IMAGE_UPLOAD_TIMEOUT_MS },
    );
    const fileUploadWaiter = waitForImageFileUploadResponse(
      page,
      IMAGE_UPLOAD_TIMEOUT_MS,
    );

    try {
      await clickCreateSubmitInSurface(surface);
    } catch (error) {
      fileUploadWaiter.cancel();
      throw error;
    }
    const stopInput = await startImageUploadGuard(page);

    try {
      const metadataResponse = await metadataResponsePromise;
      const metadata = await assertContrabassResponse(metadataResponse, '이미지 생성');
      const metadataRecord = imageRecord(metadata.data);
      const imageId = metadataRecord?.id;
      if (!imageId || metadataRecord?.name !== options.imageName) {
        throw new Error(
          `이미지 생성 응답에서 이름 또는 ID를 확인하지 못했습니다: ${JSON.stringify(metadataRecord)}`,
        );
      }
      const initialStatus = metadataRecord.status?.trim().toLocaleLowerCase();
      if (!initialStatus || IMAGE_TERMINAL_FAILURE_STATUSES.has(initialStatus)) {
        throw new Error(
          `이미지 생성 응답의 초기 상태가 올바르지 않습니다: ${initialStatus ?? '(없음)'}`,
        );
      }

      // POST로 이미지 리소스가 만들어진 즉시 이름을 보존해 QUEUED 고착도 추적할 수 있게 한다.
      saveIdsEnv(options.idsKey, options.imageName);
      resource('CREATED', 'image', options.imageName, imageId);

      const fileUploadResponse = await fileUploadWaiter.promise;
      const uploadedId = imageUploadIdFromUrl(fileUploadResponse.url());
      if (uploadedId !== imageId) {
        throw new Error(`이미지 파일 업로드 대상 ID가 일치하지 않습니다: ${uploadedId ?? '(확인 불가)'} != ${imageId}`);
      }
      if (!fileUploadResponse.ok()) {
        throw new Error(`이미지 파일 업로드가 실패했습니다. HTTP ${fileUploadResponse.status()}`);
      }

      let activeRecord: ContrabassImageRecord;
      try {
        activeRecord = await waitForImageApiActive(
          page,
          listHeaders,
          imageId,
          options.imageName,
        );
      } catch (error) {
        if (error instanceof ImageUploadTerminalError) {
          await stopInput();
          await page.reload({ waitUntil: 'domcontentloaded' });
          await waitForContrabassReady(page, options.projectName);
          await waitForContrabassListReady(page);
        }
        throw error;
      }

      await stopInput();
      // ACTIVE 확인 이후에만 페이지를 한 번 갱신해 최종 상태를 UI에서도 검증한다.
      const row = await refreshAndFindActiveImage(page, options.projectName, options.imageName);
      const rowText = await row.innerText();
      await expect(
        row.getByText(options.projectName, { exact: true }).first(),
      ).toBeVisible();
      await expect(
        row.getByText(new RegExp(`^${expectedFormat}$`, 'i')).first(),
      ).toBeVisible();
      await expect(
        row.getByText(/^(public|공개)$/i).first(),
      ).toBeVisible();

      const apiFormat = activeRecord.diskFormat?.trim().toLocaleLowerCase();
      if (apiFormat && apiFormat !== expectedFormat.toLocaleLowerCase()) {
        throw new Error(`API에서 확인한 이미지 포맷이 일치하지 않습니다: ${apiFormat} != ${expectedFormat.toLocaleLowerCase()}`);
      }
      const protectedValue = String(activeRecord.isProtected ?? '').toLocaleLowerCase();
      if (protectedValue === 'true') {
        throw new Error('API에서 확인한 이미지 보호 설정이 해제되지 않았습니다.');
      }
      if (!rowText.trim()) {
        throw new Error('이미지 목록에서 생성된 이미지 행을 읽지 못했습니다.');
      }

      const tcId = testInfo.title.split('|')[0]?.trim() || 'INT-CON-004';
      await captureStep(page, testInfo, `${tcId}-success`);
    } finally {
      fileUploadWaiter.cancel();
      await stopInput();
    }
  });
}

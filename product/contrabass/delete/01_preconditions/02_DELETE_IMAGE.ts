import { expect, type Page } from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { deleteRow } from '../../support/delete';
import {
  IDS_KEYS,
  listIdsEnvAllSections,
  removeIdsEnvValueAllSections,
  selectedImageName,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList, refreshContrabassMenuList } from '../../ui/menu';
import { applySearch } from '../../ui/table';

/*
 * 업로드 이미지 삭제(런처 [u] 이미지 업로드·삭제 > 이미지 삭제 전용).
 * 이미지는 여러 실행에 걸쳐 재활용하므로 사전조건 삭제·전체 삭제에서는 실행하지 않는다.
 * - launcher/config.mjs contrabassRunnerOptions: 사전조건·전체 삭제 실행에 --grep-invert로 이 테스트를 뺀다.
 * - launcher/ids-sections.mjs: 업로드 이미지 키를 모듈 삭제 회차 선택 키에서 뺀다.
 * ids.env는 회차 고정(getIdsEnv) 없이 모든 회차를 읽고 지운다. 검증 이미지(IMAGE_NAME)도 대상에 넣는다.
 */

/** 업로드 이미지 이름이 저장되는 ids 키. ACTIVE 키는 004 이미지와 같은 이름이라 함께 지운다. */
const UPLOADED_IMAGE_KEYS = [
  IDS_KEYS.UPLOADED_IMAGE_NAME,
  IDS_KEYS.UPLOADED_ISO_IMAGE_NAME,
  IDS_KEYS.UPLOADED_IMAGE_ACTIVE_NAME,
] as const;
const DELETE_TIMEOUT_MS = 5 * 60_000;
/** 같은 실행에서 재시도하면 이름이 같은 이미지가 여러 개 생길 수 있다. 반복 상한. */
const MAX_SAME_NAME = 5;

/** 이름이 같은 행이 없어질 때까지 하나씩 지운다. 반환: 지운 개수(이미 없으면 0). */
async function deleteImagesByName(page: Page, name: string): Promise<number> {
  const rows = page.locator('tbody tr').filter({ hasText: name });
  await openContrabassMenuList(page, CONTRABASS_MENU.image);
  for (let deleted = 0; deleted < MAX_SAME_NAME; deleted += 1) {
    await applySearch(page, name);
    const count = await rows.count();
    if (count === 0) return deleted;
    await deleteRow(page, rows.first(), name, {});
    await expect.poll(async () => {
      await refreshContrabassMenuList(page);
      await applySearch(page, name);
      return rows.count();
    }, {
      message: `"${name}" 이미지 삭제 후 목록에서 행이 줄지 않았습니다`,
      timeout: DELETE_TIMEOUT_MS,
      intervals: [2_000, 5_000, 10_000],
    }).toBeLessThan(count);
  }
  throw new Error(`"${name}" 이미지가 ${MAX_SAME_NAME}개 넘게 남아 있습니다.`);
}

export async function deleteUploadedImages(page: Page): Promise<void> {
  // 검증 이미지(IMAGE_NAME)도 지운다. 로그에서 알아볼 수 있게 단계 이름에 표시만 한다.
  const testImage = selectedImageName().trim();
  const targets = [...new Set(UPLOADED_IMAGE_KEYS.flatMap(key => listIdsEnvAllSections(key)))];
  if (targets.length === 0) {
    throw new Error('삭제할 업로드 이미지가 ids.env에 없습니다.');
  }

  const failures: DeleteFailure[] = [];
  for (const [index, name] of targets.entries()) {
    const label = name === testImage ? `${name} 이미지 삭제 (검증 이미지)` : `${name} 이미지 삭제`;
    try {
      await step(index + 1, targets.length, label, async () => {
        const deleted = await deleteImagesByName(page, name);
        detail({ name, result: deleted > 0 ? `${deleted}개 삭제` : '목록에 없음(이미 삭제됨)' });
        if (deleted > 0) resource('DELETED', 'image', name);
      });
      for (const key of UPLOADED_IMAGE_KEYS) removeIdsEnvValueAllSections(key, name);
    } catch (error) {
      failures.push({ name, detail: error instanceof Error ? error.message : String(error) });
    }
  }
  if (failures.length > 0) throw deleteFailuresError(failures);
}

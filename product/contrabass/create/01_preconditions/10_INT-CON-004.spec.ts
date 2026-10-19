import { statSync } from 'node:fs';

import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { generateResourceName, TEST_ENV } from '../../support/env';
import { createImageUpload } from './10_INT-CON-004';

const LARGE_IMAGE_BYTES = 3 * 1024 * 1024 * 1024;

function imageUploadTcTitle(filePath: string): string {
  const size = statSync(filePath).size;
  if (size >= LARGE_IMAGE_BYTES) {
    return 'INT-CON-010 | 다중 포맷 이미지 등록 및 대용량 파일 업로드 안정성 확인';
  }
  return 'INT-CON-004 | 이미지 업로드 및 ACTIVE 상태 검증';
}

const filePath = process.env.PW_IMAGE_UPLOAD_FILE?.trim();
const TC_TITLE = filePath
  ? imageUploadTcTitle(filePath)
  : 'INT-CON-004 | 이미지 업로드 및 ACTIVE 상태 검증';

test(TC_TITLE, async ({ page }, testInfo) => {
  // 파일 PUT 최대 30분 + ACTIVE 상태 대기 최대 30분과 증적 저장 시간을 확보한다.
  test.setTimeout(70 * 60 * 1000);

  if (!filePath) {
    throw new Error('[Contrabass] 업로드할 이미지 파일 경로가 지정되지 않았습니다.');
  }

  await runStep(TC_TITLE, async () => {
    await createImageUpload(page, testInfo, {
      filePath,
      imageName: generateResourceName('img'),
      projectName: TEST_ENV.projectName,
      os: process.env.PW_IMAGE_UPLOAD_OS?.trim() || 'Ubuntu',
      osVersion: process.env.PW_IMAGE_UPLOAD_OS_VERSION?.trim() || '24.04',
      minDisk: process.env.PW_IMAGE_UPLOAD_MIN_DISK?.trim() || '0',
      minRam: process.env.PW_IMAGE_UPLOAD_MIN_RAM?.trim() || '0',
      diskFormat: '',
    });
  });
});

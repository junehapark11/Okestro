import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { generateResourceName, IDS_KEYS, saveIdsEnv, TEST_ENV } from '../../support/env';
import { createImageUpload } from './10_INT-CON-004';

const TITLE_004 =
  'INT-CON-004 | 이미지 업로드 및 ACTIVE 상태 검증';
const TITLE_010 =
  'INT-CON-010 | 다중 포맷 이미지 등록 및 대용량 파일 업로드 안정성 확인';

// 런처 이미지 업로드에서 TC별로 고른 파일·OS 값을 그대로 쓴다.
const imageFile004 = process.env.PW_IMAGE_UPLOAD_FILE_004?.trim();
const imageFile010 = process.env.PW_IMAGE_UPLOAD_FILE_010?.trim();

test(TITLE_004, async ({ page }, testInfo) => {
  test.setTimeout(70 * 60 * 1000);

  const filePath = imageFile004;

  if (!filePath) {
    test.skip(
      true,
      'INT-CON-004 이미지가 선택되지 않았습니다(PW_IMAGE_UPLOAD_FILE_004).',
    );
    return;
  }

  const imageName = generateResourceName('img');
  await runStep(TITLE_004, async () => {
    await createImageUpload(page, testInfo, {
      filePath,
      imageName,
      idsKey: IDS_KEYS.UPLOADED_IMAGE_NAME,
      projectName: TEST_ENV.projectName,
      os: process.env.PW_IMAGE_UPLOAD_OS_004?.trim() || 'Ubuntu',
      osVersion: process.env.PW_IMAGE_UPLOAD_OS_VERSION_004?.trim() || '24.04',
      minDisk: '0',
      minRam: '0',
      diskFormat: '',
    });
    // ACTIVE·목록 검증까지 통과한 이미지만 런처가 검증 이미지(IMAGE_NAME) 등록 후보로 쓴다.
    saveIdsEnv(IDS_KEYS.UPLOADED_IMAGE_ACTIVE_NAME, imageName);
  });
});

test(TITLE_010, async ({ page }, testInfo) => {
  test.setTimeout(70 * 60 * 1000);

  const filePath = imageFile010;

  if (!filePath) {
    test.skip(
      true,
      'INT-CON-010 이미지가 선택되지 않았습니다(PW_IMAGE_UPLOAD_FILE_010).',
    );
    return;
  }

  await runStep(TITLE_010, async () => {
    await createImageUpload(page, testInfo, {
      filePath,
      imageName: generateResourceName('iso'),
      idsKey: IDS_KEYS.UPLOADED_ISO_IMAGE_NAME,
      projectName: TEST_ENV.projectName,
      os: process.env.PW_IMAGE_UPLOAD_OS_010?.trim() || 'Windows',
      osVersion: process.env.PW_IMAGE_UPLOAD_OS_VERSION_010?.trim() || '22H4',
      minDisk: '0',
      minRam: '0',
      diskFormat: '',
    });
  });
});

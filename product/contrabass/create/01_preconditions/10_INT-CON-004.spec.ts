import {
  readdirSync,
  statSync,
} from 'node:fs';
import {
  dirname,
  extname,
  resolve,
} from 'node:path';

import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import { generateResourceName, TEST_ENV } from '../../support/env';
import { createImageUpload } from './10_INT-CON-004';

const LARGE_IMAGE_BYTES = 3 * 1024 * 1024 * 1024;

const TITLE_004 =
  'INT-CON-004 | 이미지 업로드 및 ACTIVE 상태 검증';
const TITLE_010 =
  'INT-CON-010 | 다중 포맷 이미지 등록 및 대용량 파일 업로드 안정성 확인';

const SUPPORTED_IMAGE_EXTENSIONS = new Set([
  '.qcow2',
  '.img',
  '.raw',
  '.iso',
  '.vmdk',
  '.vhd',
  '.vhdx',
]);

function listImageCandidates(dir: string): string[] {
  return readdirSync(dir)
    .filter(name => !name.startsWith('.'))
    .map(name => resolve(dir, name))
    .filter(filePath => (
      statSync(filePath).isFile()
      && SUPPORTED_IMAGE_EXTENSIONS.has(
        extname(filePath).toLowerCase(),
      )
    ));
}

function imageFileFor004(
  selectedPath: string | undefined,
): string | undefined {
  if (!selectedPath) {
    return undefined;
  }

  if (statSync(selectedPath).size < LARGE_IMAGE_BYTES) {
    return selectedPath;
  }

  return listImageCandidates(dirname(selectedPath))
    .find(path => statSync(path).size < LARGE_IMAGE_BYTES);
}

function imageFileFor010(
  selectedPath: string | undefined,
): string | undefined {
  if (!selectedPath) {
    return undefined;
  }

  if (statSync(selectedPath).size >= LARGE_IMAGE_BYTES) {
    return selectedPath;
  }

  return listImageCandidates(dirname(selectedPath))
    .find(path => statSync(path).size >= LARGE_IMAGE_BYTES);
}

const selectedImagePath = process.env.PW_IMAGE_UPLOAD_FILE?.trim();

test(TITLE_004, async ({ page }, testInfo) => {
  test.setTimeout(70 * 60 * 1000);

  const filePath = imageFileFor004(selectedImagePath);

  if (!filePath) {
    test.skip(
      true,
      'PW_IMAGE_UPLOAD_FILE에 3GB 미만 이미지가 없습니다.',
    );
    return;
  }

  await runStep(TITLE_004, async () => {
    await createImageUpload(page, testInfo, {
      filePath,
      imageName: generateResourceName('img'),
      projectName: TEST_ENV.projectName,
      os: process.env.PW_IMAGE_UPLOAD_OS?.trim() || 'Ubuntu',
      osVersion: process.env.PW_IMAGE_UPLOAD_OS_VERSION?.trim() || '24.04',
      minDisk: '0',
      minRam: '0',
      diskFormat: '',
    });
  });
});

test(TITLE_010, async ({ page }, testInfo) => {
  test.setTimeout(70 * 60 * 1000);

  const filePath = imageFileFor010(selectedImagePath);

  if (!filePath) {
    test.skip(
      true,
      'PW_IMAGE_UPLOAD_FILE에 3GB 이상 이미지가 없습니다.',
    );
    return;
  }

  await runStep(TITLE_010, async () => {
    await createImageUpload(page, testInfo, {
      filePath,
      imageName: generateResourceName('img'),
      projectName: TEST_ENV.projectName,
      os: process.env.PW_IMAGE_UPLOAD_OS?.trim() || 'Ubuntu',
      osVersion: process.env.PW_IMAGE_UPLOAD_OS_VERSION?.trim() || '24.04',
      minDisk: '0',
      minRam: '0',
      diskFormat: '',
    });
  });
});

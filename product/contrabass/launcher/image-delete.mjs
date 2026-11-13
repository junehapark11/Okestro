import {
  stdout,
} from 'node:process';

import {
  BACK,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';
import {
  CONTRABASS_IMAGE_DELETE_LABEL,
} from './config.mjs';
import {
  readIdsSections,
} from './ids-sections.mjs';
import {
  refreshTestImage,
} from './resource-info.mjs';

/*
 * 이미지 삭제 확인 화면. 실제 삭제는 Playwright spec(delete/01_preconditions/02_DELETE_IMAGE)이 이미지 목록 화면에서 한다.
 * 대상은 ids.env 모든 회차의 업로드 이미지(img·iso)이고, 검증 이미지(IMAGE_NAME)도 표시만 하고 함께 지운다. spec과 같은 기준이다.
 */
const UPLOADED_IMAGE_KEYS = ['PW_UPLOADED_IMAGE_NAME', 'PW_UPLOADED_ISO_IMAGE_NAME', 'PW_UPLOADED_IMAGE_ACTIVE_NAME'];

function uploadedImageNames(rootDir) {
  const names = readIdsSections(rootDir)
    .flatMap(section => UPLOADED_IMAGE_KEYS.map(key => section.values[key]).filter(Boolean));
  return [...new Set(names)];
}

/** 반환: 삭제를 실행하면 true, 실행하지 않고 돌아가면 BACK. */
export async function promptContrabassImageDelete(input, showTitle, env, rootDir) {
  // 업로드 후 바꾼 IMAGE_NAME까지 반영해 검증 이미지를 표시한다.
  refreshTestImage(rootDir, env);
  const testImage = env.values.IMAGE_NAME?.trim() ?? '';
  const targets = uploadedImageNames(rootDir);

  const printHeader = () => {
    showTitle();
    stdout.write(`\n▶ ${CONTRABASS_IMAGE_DELETE_LABEL}\n`);
    stdout.write(`\n 📌 삭제할 업로드 이미지 (ids.env) ${targets.length}개\n`);
    for (const name of targets) {
      const mark = name === testImage ? ' (검증 이미지)' : '';
      stdout.write(`   • ${color.magenta}${name}${color.reset}${mark}\n`);
    }
  };

  if (targets.length === 0) {
    printHeader();
    stdout.write(`\n${color.yellow}※ 삭제할 업로드 이미지가 ids.env에 없습니다.${color.reset}\n`);
    await input.question('\n[Enter] 돌아가기');
    return BACK;
  }

  const choice = await select(input, ['삭제 실행'], {
    showDivider: false,
    backLabel: '이전 메뉴로 돌아가기',
    backPosition: 'top',
    redraw: printHeader,
  });
  return choice === BACK ? BACK : true;
}

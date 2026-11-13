import {
  existsSync,
  mkdirSync,
  readdirSync,
  statSync,
} from 'node:fs';
import {
  basename,
  extname,
  resolve,
} from 'node:path';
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
  CONTRABASS_IMAGE_UPLOAD_LABEL,
} from './config.mjs';

const SUPPORTED_IMAGE_EXTENSIONS = new Set([
  '.qcow2',
  '.img',
  '.raw',
  '.iso',
  '.vmdk',
  '.vhd',
  '.vhdx',
]);

const IMAGE_OS_OPTIONS = [
  'Ubuntu',
  'Windows',
  'CentOS',
  'RHEL',
  'Debian',
  'Rocky Linux',
];

// 설정 표시 라벨. 한글은 화면에서 두 칸을 차지해 공백으로 폭(13칸)을 맞춘다.
const LABEL = {
  file: '파일         ',
  os: 'OS           ',
  osVersion: 'OS Version   ',
  project: '소유 프로젝트',
};

// 파일 목록 맨 끝 선택지. 고르면 그 TC는 이번 실행에서 업로드하지 않는다(파일이 하나뿐이거나 한쪽만 다시 돌릴 때).
const SKIP_UPLOAD_LABEL = '업로드 안 함';
const CONFIRM_RUN_LABEL = '업로드 실행';
const CONFIRM_EXIT_LABEL = '이전 메뉴로 돌아가기';

function formatImageSize(bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  let size = bytes;
  let index = 0;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index += 1;
  }
  return `${index === 0 ? Math.round(size) : size.toFixed(2)} ${units[index]}`;
}

function listImageFiles(imageDir) {
  if (!existsSync(imageDir)) return [];

  return readdirSync(imageDir)
    .filter(name => !name.startsWith('.'))
    .map(name => resolve(imageDir, name))
    .filter(filePath => (
      statSync(filePath).isFile()
      && SUPPORTED_IMAGE_EXTENSIONS.has(extname(filePath).toLowerCase())
    ))
    .sort((a, b) => a.localeCompare(b));
}

function diskFormatFor(filePath) {
  const extension = extname(filePath).toLowerCase();
  if (extension === '.qcow2') return 'QCOW2';
  if (extension === '.img' || extension === '.raw') return 'RAW';
  if (extension === '.iso') return 'ISO';
  if (extension === '.vmdk') return 'VMDK';
  return 'VHD';
}

function printTcSettings(tc, projectName) {
  stdout.write(`\n 📌 ${tc.tcId} 업로드 설정\n`);
  if (tc.file === null) {
    stdout.write(`   • ${LABEL.file} : ${color.magenta}${SKIP_UPLOAD_LABEL}${color.reset}\n`);
    return;
  }
  const file = tc.file ? `${basename(tc.file)} (${diskFormatFor(tc.file)})` : '(미선택)';
  stdout.write(`   • ${LABEL.file} : ${color.magenta}${file}${color.reset}\n`);
  stdout.write(`   • ${LABEL.os} : ${color.magenta}${tc.os}${color.reset}\n`);
  stdout.write(`   • ${LABEL.osVersion} : ${color.magenta}${tc.osVersion}${color.reset}\n`);
  stdout.write(`   • ${LABEL.project} : ${color.magenta}${projectName || '(미설정)'}${color.reset}\n`);
}

export async function promptContrabassImageUpload(
  input,
  showTitle,
  {
    rootDir,
    projectName,
  },
) {
  const imageDir = resolve(rootDir, 'product', 'contrabass', 'images');
  mkdirSync(imageDir, { recursive: true });
  const files = listImageFiles(imageDir);
  if (files.length === 0) {
    showTitle();
    stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n`);
    stdout.write(`\n${color.yellow}※ 업로드할 이미지 파일이 없습니다. 아래 폴더에 이미지 파일을 넣어 주세요.${color.reset}\n`);
    stdout.write(`  ${imageDir}\n`);
    stdout.write('  지원 확장자: qcow2, img, raw, iso, vmdk, vhd, vhdx\n');
    await input.question('\n[Enter] 돌아가기');
    return BACK;
  }

  const fileLabels = files.map(filePath => (
    `${basename(filePath)} (${formatImageSize(statSync(filePath).size)})`
  ));
  // file: undefined는 아직 고르지 않음, null은 업로드 안 함.
  const tcs = {
    '004': { tcId: 'INT-CON-004', file: undefined, os: 'Ubuntu', osVersion: '24.04' },
    '010': { tcId: 'INT-CON-010', file: undefined, os: 'Windows', osVersion: '22H4' },
  };
  // 004·010은 각자 고른 파일과 OS 값을 그대로 쓴다. 크기로 나누지 않고 폴더의 이미지를 모두 보여 준다.
  // [0]·b는 바로 앞 단계로 돌아가고, 첫 단계에서는 메뉴로 나간다.
  const steps = [
    ['004', 'file', '파일'], ['004', 'os', 'OS'], ['004', 'osVersion', 'OS Version'],
    ['010', 'file', '파일'], ['010', 'os', 'OS'], ['010', 'osVersion', 'OS Version'],
    ['confirm', undefined, '확인'],
  ];
  let stepIndex = 0;
  let direction = 1;

  while (true) {
    const [key, field, stepLabel] = steps[stepIndex];
    // 업로드 안 함을 고른 TC는 OS 단계를 앞으로 갈 때도 뒤로 갈 때도 건너뛴다.
    if ((field === 'os' || field === 'osVersion') && tcs[key].file === null) {
      stepIndex += direction;
      continue;
    }
    const printHeader = (title, tcList, notice) => {
      showTitle();
      stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL} [${stepIndex + 1}/${steps.length}] ${title}\n`);
      for (const tc of tcList) printTcSettings(tc, projectName);
      if (notice) stdout.write(`\n${color.yellow}※ ${notice}${color.reset}\n`);
    };
    const backLabel = stepIndex === 0 ? '이전 메뉴로 돌아가기' : '이전 단계로 돌아가기';

    if (key === 'confirm') {
      // 둘 다 업로드 안 함이면 실행할 것이 없으므로 다시 고르거나 메뉴로 나가게만 한다.
      // [0]은 한 단계 뒤로, '이전 메뉴로 돌아가기'는 첫 단계의 [0]과 같은 이미지 업로드·삭제 메뉴로 바로 나간다.
      const nothingToUpload = Object.values(tcs).every(tc => tc.file === null);
      const confirmChoices = nothingToUpload
        ? [CONFIRM_EXIT_LABEL]
        : [CONFIRM_RUN_LABEL, CONFIRM_EXIT_LABEL];
      const confirmation = await select(input, confirmChoices, {
        showDivider: false,
        backLabel,
        backPosition: 'top',
        redraw: () => printHeader(
          stepLabel,
          Object.values(tcs),
          nothingToUpload ? '업로드할 이미지를 하나 이상 골라 주세요.' : undefined,
        ),
      });
      if (confirmation === BACK) {
        direction = -1;
        stepIndex -= 1;
        continue;
      }
      if (confirmation === CONFIRM_EXIT_LABEL) return BACK;
      // 업로드 안 함은 빈 값으로 넘겨 spec이 그 TC를 건너뛰게 한다.
      return {
        PW_IMAGE_UPLOAD_FILE_004: tcs['004'].file || '',
        PW_IMAGE_UPLOAD_OS_004: tcs['004'].os,
        PW_IMAGE_UPLOAD_OS_VERSION_004: tcs['004'].osVersion,
        PW_IMAGE_UPLOAD_FILE_010: tcs['010'].file || '',
        PW_IMAGE_UPLOAD_OS_010: tcs['010'].os,
        PW_IMAGE_UPLOAD_OS_VERSION_010: tcs['010'].osVersion,
      };
    }

    const tc = tcs[key];
    const title = `${tc.tcId} ${stepLabel}`;
    let result;
    if (field === 'osVersion') {
      printHeader(title, [tc], '[Enter] 현재값 유지 · [b] 이전 단계로 돌아가기');
      const answer = (await input.question(`\n   ✏️ OS Version 입력 (현재: ${tc.osVersion}) > `)).trim();
      result = answer.toLowerCase() === 'b' ? BACK : answer || tc.osVersion;
    } else {
      const choices = field === 'file' ? [...fileLabels, SKIP_UPLOAD_LABEL] : IMAGE_OS_OPTIONS;
      const currentChoice = field !== 'file'
        ? tc.os
        : tc.file === null ? SKIP_UPLOAD_LABEL : fileLabels[files.indexOf(tc.file)];
      const choice = await select(input, choices, {
        showDivider: false,
        backLabel,
        backPosition: 'top',
        defaultChoice: currentChoice,
        // 파일 목록과 '업로드 안 함' 사이를 한 줄 띄운다.
        spacerAfterIndexes: field === 'file' ? [fileLabels.length - 1] : [],
        redraw: () => printHeader(title, [tc], currentChoice ? '[Enter] 현재값 유지' : undefined),
      });
      if (choice === BACK || field === 'os') {
        result = choice;
      } else {
        result = choice === SKIP_UPLOAD_LABEL ? null : files[fileLabels.indexOf(choice)];
      }
    }

    if (result === BACK) {
      if (stepIndex === 0) return BACK;
      direction = -1;
      stepIndex -= 1;
      continue;
    }
    tc[field] = result;
    direction = 1;
    stepIndex += 1;
  }
}

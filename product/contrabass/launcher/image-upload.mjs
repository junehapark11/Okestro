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
  QUIT,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
  envPromptQuestion,
  printEnvPromptGuide,
  printEnvPromptItem,
  printSelectMenu,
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

function sleep(ms) {
  return new Promise(done => {
    setTimeout(done, ms);
  });
}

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

async function promptImageOs(input, currentOs) {
  printEnvPromptGuide('CONTRABASS 이미지 업로드');
  printEnvPromptItem({
    index: 1,
    total: 4,
    key: 'OS',
    value: currentOs,
  });
  printSelectMenu(IMAGE_OS_OPTIONS, { showDivider: false });

  while (true) {
    const answer = (await input.question(envPromptQuestion('OS'))).trim();
    const command = answer.toLowerCase();
    if (command === 'q') return QUIT;
    if (command === 'b') return BACK;
    if (answer === '') return currentOs;

    const choice = IMAGE_OS_OPTIONS[Number(answer) - 1];
    if (choice) return choice;

    stdout.write(
      `\n${color.red}❌ 잘못된 선택입니다: ${answer}${color.reset}\n`,
    );
    stdout.write(
      `${color.yellow}목록 번호를 입력하거나 Enter로 현재값을 유지하세요.${color.reset}\n`,
    );
    await sleep(3000);
    return undefined;
  }
}

function diskFormatFor(filePath) {
  const extension = extname(filePath).toLowerCase();
  if (extension === '.qcow2') return 'QCOW2';
  if (extension === '.img' || extension === '.raw') return 'RAW';
  if (extension === '.iso') return 'ISO';
  if (extension === '.vmdk') return 'VMDK';
  return 'VHD';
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
    stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n\n`);
    stdout.write(`${color.yellow}업로드할 이미지 파일이 없습니다.${color.reset}\n`);
    stdout.write(`이미지 파일을 다음 폴더에 넣어 주세요.\n${imageDir}\n`);
    stdout.write('지원 확장자: qcow2, img, raw, iso, vmdk, vhd, vhdx\n\n');
    await input.question('Enter를 누르면 이전 메뉴로 돌아갑니다...');
    return BACK;
  }

  showTitle();
  stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n`);
  const fileLabels = files.map(filePath => (
    `${basename(filePath)} (${formatImageSize(statSync(filePath).size)})`
  ));
  const fileChoice = await select(input, fileLabels, {
    showDivider: true,
    backLabel: '이전 메뉴로 돌아가기',
  });
  if (fileChoice === BACK) return BACK;
  const filePath = files[fileLabels.indexOf(fileChoice)];
  const diskFormat = diskFormatFor(filePath);

  const fields = [
    ['OS Version', '24.04', value => value.length > 0],
    ['시스템 디스크 최솟값 (GiB)', '0', value => /^\d+$/.test(value)],
    ['메모리 최솟값 (MiB)', '0', value => /^\d+$/.test(value)],
  ];
  let selectedOs = 'Ubuntu';

  while (true) {
    showTitle();
    stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n`);
    stdout.write(`\n파일: ${basename(filePath)}\n`);
    stdout.write(`포맷: ${diskFormat}\n`);
    stdout.write(`소유 프로젝트: ${projectName || '(미설정)'}\n`);
    const osChoice = await promptImageOs(input, selectedOs);
    if (osChoice === QUIT) return QUIT;
    if (osChoice === BACK) return BACK;
    if (!osChoice) continue;
    selectedOs = osChoice;

    const values = {};
    let index = 0;
    let backToOs = false;
    while (index < fields.length) {
      showTitle();
      stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n`);
      stdout.write(`\n파일: ${basename(filePath)}\n`);
      stdout.write(`포맷: ${diskFormat}\n`);
      stdout.write(`소유 프로젝트: ${projectName || '(미설정)'}\n`);
      stdout.write(`OS: ${selectedOs}\n`);
      const [label, defaultValue, isValid] = fields[index];
      const current = values[label] ?? defaultValue;
      printEnvPromptGuide('CONTRABASS 이미지 업로드');
      printEnvPromptItem({
        index: index + 2,
        total: 4,
        key: label,
        value: current,
      });
      const answer = (await input.question(
        envPromptQuestion(label, current),
      )).trim();
      const command = answer.toLowerCase();
      if (command === 'q') return QUIT;
      if (command === 'b') {
        if (index === 0) {
          backToOs = true;
          break;
        }
        index -= 1;
        continue;
      }
      const value = answer === '' ? current : answer;
      if (!isValid(value)) {
        stdout.write(`${color.red}❌ ${label} 값을 확인해 주세요.${color.reset}\n`);
        await sleep(1200);
        continue;
      }
      values[label] = value;
      index += 1;
    }
    if (backToOs) continue;

    showTitle();
    stdout.write(`\n▶ ${CONTRABASS_IMAGE_UPLOAD_LABEL} 확인\n`);
    stdout.write(`파일             : ${filePath}\n`);
    stdout.write(`포맷             : ${diskFormat}\n`);
    stdout.write(`소유 프로젝트    : ${projectName}\n`);
    stdout.write(`OS               : ${selectedOs}\n`);
    stdout.write(`OS Version       : ${values['OS Version']}\n`);
    stdout.write(`시스템 디스크 최소: ${values['시스템 디스크 최솟값 (GiB)']} GiB\n`);
    stdout.write(`메모리 최소       : ${values['메모리 최솟값 (MiB)']} MiB\n\n`);
    const confirmation = await select(input, ['업로드 실행'], {
      showDivider: true,
      backLabel: '이전 메뉴로 돌아가기',
    });
    if (confirmation === BACK) continue;

    return {
      PW_IMAGE_UPLOAD_FILE: filePath,
      PW_IMAGE_UPLOAD_OS: selectedOs,
      PW_IMAGE_UPLOAD_OS_VERSION: values['OS Version'],
      PW_IMAGE_UPLOAD_MIN_DISK: values['시스템 디스크 최솟값 (GiB)'],
      PW_IMAGE_UPLOAD_MIN_RAM: values['메모리 최솟값 (MiB)'],
    };
  }
}

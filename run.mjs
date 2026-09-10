import {
  spawn,
} from 'node:child_process';
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import {
  createInterface,
} from 'node:readline/promises';
import {
  basename,
  dirname,
  extname,
  relative,
  resolve,
} from 'node:path';
import {
  stdin,
  stdout,
} from 'node:process';
import {
  chromium,
} from '@playwright/test';
import dotenv from 'dotenv';

import {
  color,
  envPromptQuestion,
  line,
  printEnvPromptGuide,
  printEnvPromptItem,
  printHeader,
  printSelectMenu,
} from './common/utils/ui.mjs';
import {
  ContrabassResourceClient,
  readBootFactoryAccessToken,
  waitForBootFactoryAccessToken,
} from './product/contrabass/support/api-response.mts';

const rootDir = process.cwd();
const productDir = resolve(rootDir, 'product');
const playwrightConfigPath = resolve(rootDir, 'playwright.config.ts');
const envPath = resolve(dirname(playwrightConfigPath), '.env');
const envTemplatePath = resolve(rootDir, 'common', '.env.template');
const contrabassIdsPath = resolve(
  rootDir,
  '.playwright',
  'contrabass',
  'ids.env',
);
const excludedConfigKeys = new Set([
  'SCRIPT_VERSION',
]);

const productOrder = [
  'contrabass',
  'viola',
];
const hiddenProducts = new Set([
  'bootfactory',
]);
const contrabassFlows = [
  { label: '생성', directory: 'create' },
  { label: '삭제', directory: 'delete' },
];
const contrabassScenarioOrder = [
  '01_preconditions',
  '02_nova',
  '03_cinder',
  '04_swift',
  '05_octavia',
  '06_barbican',
  '07_keystone',
];
const contrabassResourceInfoLabel = '저장된 리소스 정보 보기';
const contrabassIndividualScenarioLabel = '개별 시나리오 실행';
const contrabassApiConfigLabel = 'API 목록에서 설정';
const directEnvConfigLabel = '직접 입력';
const keepEnvConfigLabel = '기존 설정 유지';
const bootFactoryLoginTimeout = 30_000;
const contrabassImageUploadLabel = '이미지 업로드';
const contrabassImageDir = resolve(productDir, 'contrabass', 'images');
const supportedImageExtensions = new Set([
  '.qcow2',
  '.img',
  '.raw',
  '.iso',
  '.vmdk',
  '.vhd',
  '.vhdx',
]);
const contrabassImageOsOptions = [
  'Ubuntu',
  'Windows',
  'CentOS',
  'RHEL',
  'Debian',
  'Rocky Linux',
];
/*
 * 메뉴/입력 단계에서 되돌아가기(0, b)와 종료(q)를 구분하는 신호입니다.
 */
const BACK = Symbol('back');
const QUIT = Symbol('quit');

async function ensureEnvFile() {
  if (!existsSync(playwrightConfigPath)) {
    throw new Error(
      `❌ playwright.config.ts 파일을 찾을 수 없습니다: ${playwrightConfigPath}`,
    );
  }

  if (existsSync(envPath)) {
    return;
  }

  if (!existsSync(envTemplatePath)) {
    throw new Error(
      `❌ .env 템플릿을 찾을 수 없습니다: ${envTemplatePath}`,
    );
  }

  copyFileSync(envTemplatePath, envPath);
  stdout.write(
    `✅ .env 파일이 없어 템플릿을 복사했습니다: ${envPath}\n`,
  );
  await sleep(2500);
}

function containsSpec(directory) {
  return readdirSync(directory).some(entry => {
    const path = resolve(directory, entry);

    if (statSync(path).isDirectory()) {
      return containsSpec(path);
    }

    return entry.endsWith('.spec.ts');
  });
}

function listProducts(directory) {
  return readdirSync(directory)
    .filter(name => {
      const path = resolve(directory, name);

      return statSync(path).isDirectory()
        && !hiddenProducts.has(name);
    })
    .sort((a, b) => {
      const orderA = productOrder.indexOf(a);
      const orderB = productOrder.indexOf(b);

      if (orderA === -1 && orderB === -1) {
        return a.localeCompare(b);
      }

      if (orderA === -1) {
        return 1;
      }

      if (orderB === -1) {
        return -1;
      }

      return orderA - orderB;
    });
}

function directoriesWithSpecs(directory) {
  return readdirSync(directory)
    .filter(name => {
      const path = resolve(directory, name);

      return statSync(path).isDirectory()
        && containsSpec(path);
    })
    .sort();
}

function contrabassScenarioDirectories(directory) {
  const directories = readdirSync(directory)
    .filter(name => statSync(resolve(directory, name)).isDirectory());
  const known = contrabassScenarioOrder
    .filter(name => directories.includes(name));
  const additional = directories
    .filter(name => !contrabassScenarioOrder.includes(name))
    .filter(name => containsSpec(resolve(directory, name)))
    .sort();

  return [...known, ...additional];
}

function contrabassSpecFiles(directory) {
  return readdirSync(directory)
    .flatMap(name => {
      const path = resolve(directory, name);

      if (statSync(path).isDirectory()) {
        return contrabassSpecFiles(path);
      }

      return name.endsWith('.spec.ts') ? [path] : [];
    })
    .filter(path => basename(path) !== '10_INT_CON_004.spec.ts')
    .sort((a, b) => a.localeCompare(b));
}

function contrabassSpecLabel(path) {
  const content = readFileSync(path, 'utf8');
  const titleMatch = content.match(
    /const\s+TC_TITLE\s*=\s*(['"`])([^'"`]+)\1/,
  );

  return titleMatch?.[2] ?? basename(path, '.spec.ts');
}

function parseEnvSections(content) {
  const sections = new Map([
    ['root', {}],
  ]);
  let current = 'root';

  for (const rawLine of content.split(/\r?\n/)) {
    const lineText = rawLine.trim();

    if (!lineText) {
      continue;
    }

    const sectionMatch = lineText.match(
      /^#\s*([A-Za-z0-9_-]+)\s*$/,
    );

    if (sectionMatch) {
      current = sectionMatch[1].toLowerCase();

      if (!sections.has(current)) {
        sections.set(current, {});
      }

      continue;
    }

    if (lineText.startsWith('#')) {
      continue;
    }

    Object.assign(
      sections.get(current),
      dotenv.parse(lineText),
    );
  }

  return sections;
}

function loadEnvSections(path) {
  if (!existsSync(path)) {
    throw new Error(
      `❌ .env 파일을 찾을 수 없습니다: ${path}`,
    );
  }

  const content = readFileSync(path, 'utf8');

  return {
    content,
    sections: parseEnvSections(content),
    values: dotenv.parse(content),
  };
}

function collectSectionValues(
  sections,
  sectionNames,
) {
  const values = {};

  for (const name of sectionNames) {
    Object.assign(
      values,
      sections.get(name.toLowerCase()) ?? {},
    );
  }

  for (const key of excludedConfigKeys) {
    delete values[key];
  }

  return values;
}

function displayEnvSection(
  contextLabel,
  values,
  changedKeys = new Set(),
) {
  stdout.write(`\n▶ ${contextLabel}\n`);
  stdout.write(
    `📌 현재 설정된 환경변수\n\n`,
  );

  displayEnvValues(values, changedKeys);
}

function displayEnvValues(
  values,
  changedKeys = new Set(),
) {
  const entries = Object.entries(values);

  if (entries.length === 0) {
    stdout.write(
      `  ${color.dim}(설정된 값 없음)${color.reset}\n`,
    );
    return;
  }

  const keyWidth = Math.max(
    ...entries.map(([key]) => key.length),
    8,
  );

  for (const [key, value] of entries) {
    const valueColor = changedKeys.has(key)
      ? color.green
      : color.magenta;

    stdout.write(
      `  • ${key.padEnd(keyWidth)} : ${valueColor}${value}${color.reset}\n`,
    );
  }
}

function formatEnvValue(value) {
  if (/[\s#"']/.test(value) || value === '') {
    return `"${value
      .replaceAll('\\', '\\\\')
      .replaceAll('"', '\\"')}"`;
  }

  return value;
}

function updateEnvFile(path, updates) {
  const content = readFileSync(path, 'utf8');
  const newline = content.includes('\r\n')
    ? '\r\n'
    : '\n';
  const lines = content.split(/\r?\n/);

  const nextLines = lines.map(rawLine => {
    const trimmed = rawLine.trim();

    if (!trimmed || trimmed.startsWith('#')) {
      return rawLine;
    }

    const match = trimmed.match(
      /^([A-Za-z_][A-Za-z0-9_]*)\s*=/,
    );

    if (!match) {
      return rawLine;
    }

    const key = match[1];

    if (!(key in updates)) {
      return rawLine;
    }

    return `${key}=${formatEnvValue(updates[key])}`;
  });

  writeFileSync(
    path,
    nextLines.join(newline),
  );
}

async function promptEnvUpdates(
  input,
  values,
  promptLabel,
  redraw,
) {
  const entries = Object.entries(values);

  if (entries.length === 0) {
    stdout.write(
      `\n${color.dim}수정할 환경변수가 없습니다.${color.reset}\n`,
    );
    return {};
  }

  const updates = {};
  let index = 0;

  while (index < entries.length) {
    const [key, current] = entries[index];
    const value = updates[key] ?? current;

    redraw?.(
      {
        ...values,
        ...updates,
      },
      new Set(
        Object.keys(updates)
          .filter(name => updates[name] !== values[name]),
      ),
    );
    printEnvPromptGuide(promptLabel);
    printEnvPromptItem({
      index: index + 1,
      total: entries.length,
      key,
      value,
    });

    const answer = (await input.question(
      envPromptQuestion(key, current),
    )).trim();
    const command = answer.toLowerCase();

    if (command === 'q') {
      return QUIT;
    }

    if (command === 'b') {
      if (index === 0) {
        return BACK;
      }

      index -= 1;
      continue;
    }

    updates[key] = answer === ''
      ? value
      : answer;
    index += 1;
  }

  return updates;
}

async function select(
  input,
  choices,
  options = {},
) {
  const paint = () => {
    options.redraw?.();
    printSelectMenu(choices, options);
  };

  paint();

  while (true) {
    const answer = (await input.question('Select> ')).trim();
    const command = answer.toLowerCase();

    if (options.allowQuit && command === 'q') {
      return QUIT;
    }

    if (
      options.backLabel
      && (
        answer === '0'
        || (options.allowBackCommand && command === 'b')
      )
    ) {
      return BACK;
    }

    if (answer === '' && options.defaultChoice) {
      return options.defaultChoice;
    }

    const letterChoice = options.letterChoices?.find(
      item => item.key.toLowerCase() === command,
    );

    if (letterChoice) {
      return letterChoice.value ?? letterChoice.label;
    }

    const choice = choices[Number(answer) - 1];

    if (choice) {
      return choice;
    }

    stdout.write(
      `\n${color.red}❌ 잘못된 선택입니다: ${answer}${color.reset}\n`,
    );
    stdout.write(
      `${color.yellow}다시 입력해 주세요.${color.reset}\n`,
    );
    await sleep(3000);
    paint();
  }
}

async function selectContrabassIndividualScenario(
  input,
  scenarios,
  scenarioPath,
  flow,
  showTitle,
) {
  while (true) {
    const scenario = await select(
      input,
      scenarios.filter(name => containsSpec(resolve(scenarioPath, name))),
      {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        redraw: () => {
          showTitle();
          stdout.write(`\n▶ ${flow.label} 개별 실행 모듈 선택\n`);
        },
      },
    );

    if (scenario === BACK) return BACK;

    const specs = contrabassSpecFiles(resolve(scenarioPath, scenario));
    if (specs.length === 0) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${scenario}에 개별 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await input.question('계속하려면 Enter를 누르세요...');
      continue;
    }

    const labels = specs.map(contrabassSpecLabel);
    const selected = await select(
      input,
      labels,
      {
        showDivider: false,
        backLabel: '모듈 선택으로 돌아가기',
        backPosition: 'top',
        redraw: () => {
          showTitle();
          stdout.write(`\n▶ ${scenario} 개별 시나리오 선택\n`);
          if (scenario === '02_nova') {
            stdout.write(
              `${color.yellow}※ 일부 시나리오는 앞선 시나리오에서 생성한 자원이 필요합니다.${color.reset}\n`,
            );
          }
        },
      },
    );

    if (selected === BACK) continue;

    const selectedIndex = labels.indexOf(selected);
    return relative(rootDir, specs[selectedIndex]).replaceAll('\\', '/');
  }
}

function contrabassResourceChoiceLabels(resources) {
  const nameCounts = resources.reduce((counts, resource) => {
    counts.set(resource.name, (counts.get(resource.name) ?? 0) + 1);
    return counts;
  }, new Map());

  return resources.map(resource => (
    nameCounts.get(resource.name) > 1
      ? `${resource.name} (${resource.id})`
      : resource.name
  ));
}

function displayContrabassApiSelections(selections) {
  const entries = [
    ['공급자', selections.provider],
    ['프로젝트', selections.project],
    ['이미지', selections.image],
    ['스토리지 프로토콜', selections.storageProtocol],
  ].filter(([, resource]) => resource);

  if (entries.length === 0) return;

  stdout.write('\n📌 현재 선택\n\n');
  for (const [label, resource] of entries) {
    stdout.write(
      `  • ${label.padEnd(12)} : ${color.magenta}${resource.name}${color.reset}\n`,
    );
  }
}

async function selectContrabassApiResource(
  input,
  resources,
  {
    title,
    backLabel,
    redraw,
    selections,
    currentValue,
  },
) {
  if (resources.length === 0) {
    throw new Error(
      `[Contrabass 환경설정] 조회된 ${title} 항목이 없습니다. 대상 환경의 권한과 리소스를 확인해 주세요.`,
    );
  }

  const labels = contrabassResourceChoiceLabels(resources);
  const currentResourceIndex = resources.findIndex(resource => (
    resource.id === currentValue || resource.name === currentValue
  ));
  const defaultChoice = currentResourceIndex >= 0
    ? labels[currentResourceIndex]
    : undefined;
  const choice = await select(
    input,
    labels,
    {
      backLabel,
      allowBackCommand: true,
      allowQuit: true,
      defaultChoice,
      redraw: () => {
        redraw?.();
        stdout.write(`\n▶ ${title} 선택\n`);
        displayContrabassApiSelections(selections);
        printEnvPromptGuide(`CONTRABASS ${title}`);
        stdout.write(
          defaultChoice
            ? `현재 ${title}: ${color.magenta}${resources[currentResourceIndex].name}${color.reset}\n`
            : `현재 ${title}: ${color.dim}(API 목록에 현재값 없음)${color.reset}\n`,
        );
      },
    },
  );

  if (choice === BACK || choice === QUIT) return choice;
  return resources[labels.indexOf(choice)];
}

async function authenticateBootFactoryForResourceSetup(
  page,
  {
    username,
    password,
    emailCode,
  },
) {
  const missingVariables = [
    !username && 'USERNAME',
    !password && 'PASSWORD',
  ].filter(Boolean);

  if (missingVariables.length > 0) {
    throw new Error(
      `.env 파일에 다음 값을 설정해 주세요: ${missingVariables.join(', ')}`,
    );
  }

  try {
    await page.goto('/login', {
      waitUntil: 'domcontentloaded',
      timeout: bootFactoryLoginTimeout,
    });
  } catch (error) {
    if (new URL(page.url()).pathname.includes('/login')) throw error;
  }

  if (!new URL(page.url()).pathname.includes('/login')) return;

  const usernameInput = page.locator('input[name="username"]').first();
  const passwordInput = page.locator('input[name="password"]').first();
  await usernameInput.waitFor({
    state: 'visible',
    timeout: bootFactoryLoginTimeout,
  });
  await passwordInput.waitFor({
    state: 'visible',
    timeout: bootFactoryLoginTimeout,
  });
  await usernameInput.fill(username);
  await passwordInput.fill(password);
  await page
    .locator(
      'button[type="submit"], button:has-text("Login"), button:has-text("로그인")',
    )
    .first()
    .click();

  const otpInput = page
    .locator(
      'input[placeholder*="verification code"], input[placeholder*="인증"], input[placeholder*="otp"], input[placeholder*="OTP"]',
    )
    .first();
  const passwordChangeText = page
    .getByText('비밀번호 변경', { exact: true })
    .first();

  await Promise.race([
    otpInput.waitFor({ state: 'visible', timeout: bootFactoryLoginTimeout }),
    passwordChangeText.waitFor({
      state: 'visible',
      timeout: bootFactoryLoginTimeout,
    }),
    waitForBootFactoryAccessToken(page, bootFactoryLoginTimeout),
    page.waitForURL(
      url => !url.pathname.includes('/login'),
      { timeout: bootFactoryLoginTimeout },
    ),
  ]).catch(() => {
    throw new Error(
      '[Contrabass 환경설정] BootFactory 로그인 결과를 확인하지 못했습니다.',
    );
  });

  if (await passwordChangeText.isVisible().catch(() => false)) {
    await page.getByRole('button', { name: '취소' }).first().click();
    await otpInput.waitFor({
      state: 'visible',
      timeout: bootFactoryLoginTimeout,
    });
  }

  if (await otpInput.isVisible().catch(() => false)) {
    if (!emailCode) {
      throw new Error(
        '이메일 인증이 필요합니다. .env 파일에 BF_EMAIL_CODE를 설정해 주세요.',
      );
    }
    await otpInput.fill(emailCode);
    await otpInput.press('Enter');
  }

  await waitForBootFactoryAccessToken(page, bootFactoryLoginTimeout);
}

async function configureContrabassFromApi(
  input,
  env,
  redraw,
) {
  const browser = await chromium.launch({
    headless: true,
  });

  try {
    redraw?.();
    stdout.write('\n▶ CONTRABASS API 환경설정\n\n');
    stdout.write('🔑 BootFactory 로그인 및 API 세션을 준비합니다...\n');

    const context = await browser.newContext({
      baseURL: env.values.BASE_URL,
      ignoreHTTPSErrors: true,
      locale: 'ko-KR',
    });
    const page = await context.newPage();
    await authenticateBootFactoryForResourceSetup(page, {
      username: env.values.USERNAME,
      password: env.values.PASSWORD,
      emailCode: env.values.BF_EMAIL_CODE,
    });
    const accessToken = await readBootFactoryAccessToken(page);
    const resourceClient = new ContrabassResourceClient(
      context.request,
      accessToken,
    );
    const providers = await resourceClient.listProviders();

    providerLoop: while (true) {
      const selections = {};
      const provider = await selectContrabassApiResource(
        input,
        providers,
        {
          title: '공급자',
          backLabel: 'CONTRABASS 환경설정으로 돌아가기',
          redraw,
          selections,
          currentValue: env.values.TEST_PROVIDER_NAME,
        },
      );
      if (provider === QUIT) return QUIT;
      if (provider === BACK) return BACK;
      selections.provider = provider;

      const projects = await resourceClient.listProjects(provider);

      projectLoop: while (true) {
        const project = await selectContrabassApiResource(
          input,
          projects,
          {
            title: '프로젝트',
            backLabel: '공급자 선택으로 돌아가기',
            redraw,
            selections,
            currentValue: env.values.TEST_PROJECT_NAME,
          },
        );
        if (project === QUIT) return QUIT;
        if (project === BACK) continue providerLoop;
        selections.project = project;
        delete selections.image;
        delete selections.storageProtocol;

        const images = await resourceClient.listImages(
          provider,
          project,
        );

        imageLoop: while (true) {
          const image = await selectContrabassApiResource(
            input,
            images,
            {
              title: '이미지',
              backLabel: '프로젝트 선택으로 돌아가기',
              redraw,
              selections,
              currentValue: env.values.TEST_IMAGE_NAME,
            },
          );
          if (image === QUIT) return QUIT;
          if (image === BACK) {
            delete selections.project;
            delete selections.image;
            delete selections.storageProtocol;
            continue projectLoop;
          }
          selections.image = image;
          delete selections.storageProtocol;

          const storageBackendOptions = await resourceClient
            .listStorageBackends(project);

          storageProtocolLoop: while (true) {
            const selectedStorageProtocol = await selectContrabassApiResource(
              input,
              storageBackendOptions,
              {
                title: '스토리지 백엔드 프로토콜',
                backLabel: '이미지 선택으로 돌아가기',
                redraw,
                selections,
                currentValue: env.values.TEST_STORAGE_BACKEND_NAME,
              },
            );
            if (selectedStorageProtocol === QUIT) return QUIT;
            if (selectedStorageProtocol === BACK) {
              delete selections.image;
              delete selections.storageProtocol;
              continue imageLoop;
            }
            selections.storageProtocol = selectedStorageProtocol;

            const saveAction = await select(
              input,
              ['선택한 설정 저장'],
              {
                backLabel: '스토리지 백엔드 선택으로 돌아가기',
                allowBackCommand: true,
                allowQuit: true,
                redraw: () => {
                  redraw?.();
                  stdout.write('\n▶ CONTRABASS API 환경설정 확인\n');
                  displayContrabassApiSelections(selections);
                },
              },
            );
            if (saveAction === QUIT) return QUIT;
            if (saveAction === BACK) continue storageProtocolLoop;

            return {
              TEST_PROVIDER_NAME: provider.name,
              TEST_PROJECT_NAME: project.name,
              TEST_IMAGE_NAME: image.name,
              TEST_STORAGE_BACKEND_NAME: selectedStorageProtocol.id,
            };
          }
        }
      }
    }
  } finally {
    await browser.close();
  }
}

async function selectContrabassAction(input) {
  stdout.write('\n▶ CONTRABASS 메뉴\n\n');
  stdout.write('테스트 실행\n');
  stdout.write('[1] 생성\n');
  stdout.write('[2] 삭제\n\n');
  stdout.write('관리 메뉴\n');
  stdout.write(`[3] ${contrabassResourceInfoLabel}\n`);
  stdout.write(`[4] ${contrabassImageUploadLabel}\n\n`);
  stdout.write('[0] 이전 메뉴로 돌아가기\n\n');

  const answer = (await input.question('Select> ')).trim();
  if (answer === '0') return BACK;
  if (answer === '1') return contrabassFlows[0];
  if (answer === '2') return contrabassFlows[1];
  if (answer === '3') return contrabassResourceInfoLabel;
  if (answer === '4') return contrabassImageUploadLabel;
  throw new Error(`❌ 잘못된 선택입니다: ${answer}`);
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

function listContrabassImageFiles() {
  if (!existsSync(contrabassImageDir)) return [];

  return readdirSync(contrabassImageDir)
    .filter(name => !name.startsWith('.'))
    .map(name => resolve(contrabassImageDir, name))
    .filter(filePath => {
      if (!statSync(filePath).isFile()) return false;
      return supportedImageExtensions.has(extname(filePath).toLowerCase());
    })
    .sort((a, b) => a.localeCompare(b));
}

async function promptContrabassImageOs(input, currentOs) {
  printEnvPromptGuide('CONTRABASS 이미지 업로드');
  printEnvPromptItem({
    index: 1,
    total: 4,
    key: 'OS',
    value: currentOs,
  });
  printSelectMenu(contrabassImageOsOptions, {
    showDivider: false,
  });

  while (true) {
    const answer = (await input.question(
      envPromptQuestion('OS'),
    )).trim();
    const command = answer.toLowerCase();
    if (command === 'q') return QUIT;
    if (command === 'b') return BACK;
    if (answer === '') return currentOs;

    const choice = contrabassImageOsOptions[Number(answer) - 1];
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

async function promptContrabassImageUpload(input, showTitle) {
  mkdirSync(contrabassImageDir, { recursive: true });
  const files = listContrabassImageFiles();
  if (files.length === 0) {
    showTitle();
    stdout.write(`\n▶ ${contrabassImageUploadLabel}\n\n`);
    stdout.write(`${color.yellow}업로드할 이미지 파일이 없습니다.${color.reset}\n`);
    stdout.write(`이미지 파일을 다음 폴더에 넣어 주세요.\n${contrabassImageDir}\n`);
    stdout.write('지원 확장자: qcow2, img, raw, iso, vmdk, vhd, vhdx\n\n');
    await input.question('Enter를 누르면 이전 메뉴로 돌아갑니다...');
    return BACK;
  }

  showTitle();
  stdout.write(`\n▶ ${contrabassImageUploadLabel}\n`);
  const fileChoice = await select(
    input,
    files.map(filePath => `${basename(filePath)} (${formatImageSize(statSync(filePath).size)})`),
    {
      showDivider: true,
      backLabel: '이전 메뉴로 돌아가기',
    },
  );
  if (fileChoice === BACK) return BACK;
  const fileIndex = files.findIndex(filePath => (
    `${basename(filePath)} (${formatImageSize(statSync(filePath).size)})` === fileChoice
  ));
  const filePath = files[fileIndex];
  const extension = extname(filePath).toLowerCase();
  const diskFormat = extension === '.qcow2'
    ? 'QCOW2'
    : extension === '.img' || extension === '.raw'
      ? 'RAW'
      : extension === '.iso'
        ? 'ISO'
        : extension === '.vmdk'
          ? 'VMDK'
          : 'VHD';

  const fields = [
    ['OS Version', '24.04', value => value.length > 0],
    ['시스템 디스크 최솟값 (GiB)', '0', value => /^\d+$/.test(value)],
    ['메모리 최솟값 (MiB)', '0', value => /^\d+$/.test(value)],
  ];
  let selectedOs = 'Ubuntu';

  while (true) {
    showTitle();
    stdout.write(`\n▶ ${contrabassImageUploadLabel}\n`);
    stdout.write(`\n파일: ${basename(filePath)}\n`);
    stdout.write(`포맷: ${diskFormat}\n`);
    stdout.write(`소유 프로젝트: ${loadEnvSections(envPath).values.TEST_PROJECT_NAME || '(미설정)'}\n`);
    const osChoice = await promptContrabassImageOs(input, selectedOs);
    if (osChoice === QUIT) return QUIT;
    if (osChoice === BACK) return BACK;
    if (!osChoice) continue;
    selectedOs = osChoice;

    const values = {};
    let index = 0;
    let backToOs = false;
    while (index < fields.length) {
      showTitle();
      stdout.write(`\n▶ ${contrabassImageUploadLabel}\n`);
      stdout.write(`\n파일: ${basename(filePath)}\n`);
      stdout.write(`포맷: ${diskFormat}\n`);
      stdout.write(`소유 프로젝트: ${loadEnvSections(envPath).values.TEST_PROJECT_NAME || '(미설정)'}\n`);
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
    stdout.write(`\n▶ ${contrabassImageUploadLabel} 확인\n`);
    stdout.write(`파일             : ${filePath}\n`);
    stdout.write(`포맷             : ${diskFormat}\n`);
    stdout.write(`소유 프로젝트    : ${loadEnvSections(envPath).values.TEST_PROJECT_NAME}\n`);
    stdout.write(`OS               : ${selectedOs}\n`);
    stdout.write(`OS Version       : ${values['OS Version']}\n`);
    stdout.write(`시스템 디스크 최소: ${values['시스템 디스크 최솟값 (GiB)']} GiB\n`);
    stdout.write(`메모리 최소       : ${values['메모리 최솟값 (MiB)']} MiB\n\n`);
    const confirmation = await select(
      input,
      ['업로드 실행'],
      {
        showDivider: true,
        backLabel: '이전 메뉴로 돌아가기',
      },
    );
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

function updateContrabassIdsValue(key, value) {
  mkdirSync(dirname(contrabassIdsPath), { recursive: true });
  const existing = existsSync(contrabassIdsPath)
    ? readFileSync(contrabassIdsPath, 'utf8')
    : '# Playwright E2E resource names\n';
  const lineText = `export ${key}=${value}`;
  const pattern = new RegExp(`^export ${key}=.*$`, 'm');
  const content = pattern.test(existing)
    ? existing.replace(pattern, lineText)
    : `${existing.replace(/\s*$/, '')}\n${lineText}\n`;
  writeFileSync(contrabassIdsPath, content, { encoding: 'utf8', mode: 0o600 });
}

function removeContrabassIdsValue(key) {
  if (!existsSync(contrabassIdsPath)) return;
  const content = readFileSync(contrabassIdsPath, 'utf8')
    .split(/\r?\n/)
    .filter(lineText => !new RegExp(`^export ${key}=`).test(lineText))
    .join('\n');
  writeFileSync(contrabassIdsPath, content, { encoding: 'utf8', mode: 0o600 });
}

async function chooseContrabassUploadedImage(input, showTitle) {
  if (!existsSync(contrabassIdsPath)) return;
  const values = dotenv.parse(readFileSync(contrabassIdsPath, 'utf8'));
  const uploaded = values.PW_UPLOADED_IMAGE_NAME?.trim();
  if (!uploaded) return;

  showTitle();
  stdout.write('\n▶ 후속 테스트 이미지 선택\n\n');
  stdout.write(`업로드된 이미지: ${uploaded}\n`);
  const choice = await select(
    input,
    ['업로드한 이미지 사용', '기존 TEST_IMAGE_NAME 사용'],
    {
      showDivider: true,
      backLabel: '선택하지 않고 이전 메뉴로 돌아가기',
    },
  );
  if (choice === '업로드한 이미지 사용') {
    updateContrabassIdsValue('PW_ACTIVE_IMAGE_NAME', uploaded);
    stdout.write(`\n업로드한 이미지를 후속 테스트 이미지로 지정했습니다: ${uploaded}\n`);
  } else if (choice === '기존 TEST_IMAGE_NAME 사용') {
    removeContrabassIdsValue('PW_ACTIVE_IMAGE_NAME');
    stdout.write('\n기존 TEST_IMAGE_NAME을 후속 테스트 이미지로 유지합니다.\n');
  }
}

async function showContrabassResourceInfo(input, showTitle) {
  while (true) {
    showTitle();
    stdout.write('\n▶ 저장된 CONTRABASS 리소스 정보\n\n');
    stdout.write(`📁 저장 파일\n${contrabassIdsPath}\n\n`);

    const values = existsSync(contrabassIdsPath)
      ? dotenv.parse(readFileSync(contrabassIdsPath, 'utf8'))
      : {};
    const entries = Object.entries(values)
      .filter(([key]) => key.startsWith('PW_'));

    if (entries.length === 0) {
      stdout.write(`${color.dim}(저장된 리소스 정보 없음)${color.reset}\n`);
    } else {
      displayEnvValues(Object.fromEntries(entries));
    }

    stdout.write(`\n총 ${entries.length}개 항목이 저장되어 있습니다.\n`);
    stdout.write(`${color.dim}※ 저장값은 자원명과 설정값이며 실제 UUID가 아닙니다.${color.reset}\n`);

    const action = await select(
      input,
      ['ids.env 값 초기화'],
      {
        showDivider: true,
        backLabel: '이전 메뉴로 돌아가기',
      },
    );
    if (action === BACK) return;
    if (action !== 'ids.env 값 초기화') continue;

    if (entries.length === 0) {
      stdout.write(`\n${color.dim}초기화할 값이 없습니다.${color.reset}\n`);
      continue;
    }

    const confirm = await select(
      input,
      ['초기화 실행'],
      {
        showDivider: true,
        backLabel: '취소',
      },
    );
    if (confirm !== '초기화 실행') continue;

    mkdirSync(dirname(contrabassIdsPath), { recursive: true });
    writeFileSync(
      contrabassIdsPath,
      [
        '# Playwright E2E resource names',
        `# Cleared at ${new Date().toISOString()}`,
        '',
      ].join('\n'),
      { encoding: 'utf8', mode: 0o600 },
    );
    stdout.write(`\nids.env 값을 초기화했습니다.\n${contrabassIdsPath}\n`);
  }
}

async function confirmEnvSection(
  input,
  contextLabel,
  sectionNames,
  promptLabel,
  selectOptions = {},
  redraw,
  configureFromApi,
) {
  while (true) {
    let env = loadEnvSections(envPath);
    const sectionValues = collectSectionValues(
      env.sections,
      sectionNames,
    );

    const actions = configureFromApi
      ? [
        contrabassApiConfigLabel,
        directEnvConfigLabel,
        keepEnvConfigLabel,
      ]
      : [
        '새로운 설정 적용',
        keepEnvConfigLabel,
      ];
    const directActionNumber = configureFromApi ? 2 : 1;
    const action = await select(
      input,
      actions,
      {
        ...selectOptions,
        redraw: () => {
          redraw?.();
          displayEnvSection(
            contextLabel,
            sectionValues,
          );
        },
      },
    );

    if (action === BACK) {
      return BACK;
    }

    if (action === keepEnvConfigLabel) {
      return env;
    }

    let updates;
    if (action === contrabassApiConfigLabel) {
      try {
        updates = await configureFromApi(
          input,
          env,
          redraw,
        );
      } catch (error) {
        redraw?.();
        stdout.write(
          `\n${color.red}❌ ${error instanceof Error ? error.message : String(error)}${color.reset}\n\n`,
        );
        await input.question('계속하려면 Enter를 누르세요...');
        continue;
      }
    } else {
      updates = await promptEnvUpdates(
        input,
        sectionValues,
        promptLabel,
        (currentValues, changedKeys) => {
          redraw?.();
          displayEnvSection(
            contextLabel,
            currentValues,
            changedKeys,
          );
          printSelectMenu(
            actions,
            selectOptions,
          );
          stdout.write(`Select > ${directActionNumber}\n`);
        },
      );
    }

    if (updates === QUIT) {
      return QUIT;
    }

    if (updates === BACK) {
      redraw?.();
      continue;
    }

    if (Object.keys(updates).length > 0) {
      updateEnvFile(envPath, updates);
    }

    env = loadEnvSections(envPath);
    stdout.write('\n');
    displayEnvValues(
      collectSectionValues(env.sections, sectionNames),
      new Set(
        Object.keys(updates)
          .filter(name => updates[name] !== sectionValues[name]),
      ),
    );
    await sleep(3000);

    return env;
  }
}

function sleep(ms) {
  return new Promise(done => {
    setTimeout(done, ms);
  });
}

function createInput() {
  return createInterface({
    input: stdin,
    output: stdout,
  });
}

function waitForEnter() {
  const wait = createInput();

  return wait.question('계속하려면 Enter를 누르세요...').then(() => {
    wait.close();
  });
}

function runPlaywright(target, values, product) {
  return new Promise(done => {
    const args = [
      resolve(rootDir, 'node_modules', '@playwright', 'test', 'cli.js'),
      'test',
      target,
    ];

    if (product === 'contrabass') {
      args.push(
        '--project=contrabass-chromium',
        '--workers=1',
      );
      if (
        target === 'product/contrabass/create'
        || target === 'product/contrabass/create/01_preconditions'
      ) {
        args.push('--grep-invert=INT_CON_004|INT_CON_010');
      }
    }

    const testProcess = spawn(
      process.execPath,
      args,
      {
        cwd: rootDir,
        env: {
          ...process.env,
          ...values,
          DOTENV_CONFIG_PATH: envPath,
          PW_SKIP_GLOBAL_AUTH:
            '',
          PW_AUTH_PRODUCT:
            product === 'contrabass' ? 'contrabass' : '',
        },
        stdio: 'inherit',
      },
    );

    testProcess.on('exit', code => {
      done(code ?? 1);
    });
    testProcess.on('error', error => {
      console.error(
        `❌ Playwright를 실행하지 못했습니다: ${error.message}`,
      );
      done(1);
    });
  });
}

function quit(input) {
  stdout.write(
    `\n${color.dim}스크립트를 종료합니다.${color.reset}\n`,
  );
  input.close();
  process.exit(0);
}

let input = createInput();

try {
  await ensureEnvFile();

  const products = listProducts(productDir);

  let env = loadEnvSections(envPath);
  const scriptVersion = env.values.SCRIPT_VERSION;

  if (!scriptVersion) {
    throw new Error(
      '❌ .env 파일에 SCRIPT_VERSION 값을 설정해주세요',
    );
  }

  let product;

  const showTitle = () => {
    console.clear();
    printHeader(products, scriptVersion);
  };

  while (true) {
    const commonEnv = await confirmEnvSection(
      input,
      '환경 설정\n',
      [
        'root',
        'bootfactory',
      ],
      '공통',
      {},
      showTitle,
    );

    if (commonEnv === QUIT) {
      quit(input);
    }

    env = commonEnv;

    while (true) {
      product = await select(
        input,
        products,
        {
          showDivider: false,
          backLabel: '이전 메뉴로 돌아가기',
          redraw: () => {
            showTitle();
            stdout.write(`\n▶ 제품 선택\n`);
          },
        },
      );

      if (product === BACK) {
        break;
      }

      while (true) {
        const productEnv = await confirmEnvSection(
          input,
          `${product.toUpperCase()} 환경 설정\n`,
          [product],
          product.toUpperCase(),
          {
            backLabel: product === 'contrabass'
              ? '이전 메뉴로 돌아가기'
              : '이전 단계로 돌아가기',
          },
          showTitle,
          product === 'contrabass'
            ? configureContrabassFromApi
            : undefined,
        );

        if (productEnv === QUIT) {
          quit(input);
        }

        if (productEnv === BACK) {
          break;
        }

        env = productEnv;

        const productPath = resolve(productDir, product);

        if (!containsSpec(productPath)) {
          throw new Error(
            `❌ product/${product}에 실행할 .spec.ts 파일이 없습니다`,
          );
        }

        while (true) {
          let flow;
          let scenarioPath = productPath;
          let targetRoot = `product/${product}`;

          if (product === 'contrabass') {
            showTitle();
            const action = await selectContrabassAction(input);

            if (action === BACK) break;
            if (action === contrabassResourceInfoLabel) {
              await showContrabassResourceInfo(input, showTitle);
              continue;
            }
            if (action === contrabassImageUploadLabel) {
              const uploadValues = await promptContrabassImageUpload(input, showTitle);
              if (uploadValues === BACK) continue;
              if (uploadValues === QUIT) quit(input);

              stdout.write('\n이미지 업로드가 ACTIVE가 될 때까지 브라우저 페이지를 조작하지 마세요.\n');
              input.close();
              const exitCode = await runPlaywright(
                'product/contrabass/create/01_preconditions/10_INT_CON_004.spec.ts',
                {
                  ...env.values,
                  ...uploadValues,
                },
                product,
              );
              input = createInput();

              if (exitCode === 0) {
                await chooseContrabassUploadedImage(input, showTitle);
              }
              stdout.write('\n');
              stdout.write(
                exitCode === 0
                  ? `${color.green}이미지 업로드 성공${color.reset}\n`
                  : `${color.red}이미지 업로드 실패${color.reset}\n`,
              );
              input.close();
              await waitForEnter();
              input = createInput();
              continue;
            }
            flow = action;
            scenarioPath = resolve(productPath, flow.directory);
            targetRoot = `product/${product}/${flow.directory}`;
          }

          const scenarios = product === 'contrabass'
            ? contrabassScenarioDirectories(scenarioPath)
            : directoriesWithSpecs(scenarioPath);

          while (true) {
            const scenario = await select(
              input,
              scenarios,
              {
                showDivider: false,
                backLabel: '이전 메뉴로 돌아가기',
                backPosition: 'top',
                letterChoices: [
                  {
                    key: 'a',
                    label: '전체 시나리오 실행',
                    value: '전체',
                  },
                  ...(product === 'contrabass'
                    ? [{
                      key: 's',
                      label: contrabassIndividualScenarioLabel,
                    }]
                    : []),
                ],
                redraw: () => {
                  showTitle();
                  stdout.write(
                    `\n▶ ${flow ? `${flow.label} 시나리오 선택` : '시나리오 선택'}\n`,
                  );
                },
              },
            );

            if (scenario === BACK) break;

            let individualTarget;
            if (product === 'contrabass'
              && scenario === contrabassIndividualScenarioLabel) {
              individualTarget = await selectContrabassIndividualScenario(
                input,
                scenarios,
                scenarioPath,
                flow,
                showTitle,
              );
              if (individualTarget === BACK) continue;
            }

            if (!individualTarget
              && scenario !== '전체'
              && !containsSpec(resolve(scenarioPath, scenario))) {
              stdout.write(
                `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
              );
              await input.question('계속하려면 Enter를 누르세요...');
              continue;
            }

            const targets = individualTarget
              ? [individualTarget]
              : scenario === '전체' && flow?.directory === 'delete'
              ? [...scenarios]
                .filter(name => containsSpec(resolve(scenarioPath, name)))
                .reverse()
                .map(name => `${targetRoot}/${name}`)
              : [scenario === '전체' ? targetRoot : `${targetRoot}/${scenario}`];

            input.close();
            let passed = true;

            for (const target of targets) {
              stdout.write(`\n${line.double}\n`);
              stdout.write(
                `▶ 실행: ${color.cyan}${target}${color.reset}\n\n`,
              );
              const exitCode = await runPlaywright(
                target,
                env.values,
                product,
              );
              if (exitCode !== 0) passed = false;
            }

            stdout.write('\n');
            stdout.write(
              passed
                ? `${color.green}시나리오 수행 성공${color.reset}\n`
                : `${color.red}시나리오 수행 실패${color.reset}\n`,
            );
            await waitForEnter();
            input = createInput();
          }

          if (product !== 'contrabass') break;
        }
      }
    }
  }
} catch (error) {
  input.close();
  console.error(
    error instanceof Error
      ? error.message
      : error,
  );
  process.exitCode = 1;
}

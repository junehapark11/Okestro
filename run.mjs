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
  dirname,
  resolve,
} from 'node:path';
import {
  stdin,
  stdout,
} from 'node:process';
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

    if (options.backLabel && answer === '0') {
      return BACK;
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

async function selectContrabassAction(input) {
  stdout.write('\n▶ CONTRABASS 메뉴\n\n');
  stdout.write('테스트 실행\n');
  stdout.write('[1] 생성\n');
  stdout.write('[2] 삭제\n\n');
  stdout.write('관리 메뉴\n');
  stdout.write(`[3] ${contrabassResourceInfoLabel}\n\n`);
  stdout.write('[0] 이전 메뉴로 돌아가기\n\n');

  const answer = (await input.question('Select> ')).trim();
  if (answer === '0') return BACK;
  if (answer === '1') return contrabassFlows[0];
  if (answer === '2') return contrabassFlows[1];
  if (answer === '3') return contrabassResourceInfoLabel;
  throw new Error(`❌ 잘못된 선택입니다: ${answer}`);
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
) {
  while (true) {
    let env = loadEnvSections(envPath);
    const sectionValues = collectSectionValues(
      env.sections,
      sectionNames,
    );

    const action = await select(
      input,
      [
        '새로운 설정 적용',
        '기존 설정 유지',
      ],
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

    if (action === '기존 설정 유지') {
      return env;
    }

    const updates = await promptEnvUpdates(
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
          [
            '새로운 설정 적용',
            '기존 설정 유지',
          ],
          selectOptions,
        );
        stdout.write('Select > 1\n');
      },
    );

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
    const command = resolve(
      rootDir,
      'node_modules',
      '.bin',
      process.platform === 'win32'
        ? 'playwright.cmd'
        : 'playwright',
    );
    const args = ['test', target];

    if (product === 'contrabass') {
      args.push(
        '--project=contrabass-chromium',
        '--workers=1',
      );
    }

    const testProcess = spawn(
      command,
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
              ['전체', ...scenarios],
              {
                showDivider: false,
                backLabel: '이전 메뉴로 돌아가기',
                backPosition: 'top',
                redraw: () => {
                  showTitle();
                  stdout.write(
                    `\n▶ ${flow ? `${flow.label} 시나리오 선택` : '시나리오 선택'}\n`,
                  );
                },
              },
            );

            if (scenario === BACK) break;

            if (scenario !== '전체'
              && !containsSpec(resolve(scenarioPath, scenario))) {
              stdout.write(
                `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
              );
              await input.question('계속하려면 Enter를 누르세요...');
              continue;
            }

            const targets = scenario === '전체' && flow?.directory === 'delete'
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

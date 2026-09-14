import {
  copyFileSync,
  existsSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';
import {
  dirname,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import dotenv from 'dotenv';

import {
  BACK,
  QUIT,
  select,
} from './utils/menu.mjs';
import {
  color,
  envPromptQuestion,
  printContrabassEnvSetupGuide,
  printEnvPromptGuide,
  printEnvPromptItem,
} from './utils/ui.mjs';

export function createEnvironmentManager(rootDir) {
  const playwrightConfigPath = resolve(rootDir, 'playwright.config.ts');
  const envPath = resolve(dirname(playwrightConfigPath), '.env');
  const envTemplatePath = resolve(rootDir, 'common', '.env.template');
  const excludedConfigKeys = new Set([
    'SCRIPT_VERSION',
  ]);
  const keepEnvConfigLabel = '기존 설정 유지';
  const continueTestConfigLabel = '현재 설정으로 테스트 계속';
  const verificationEnvConfigLabel = '검증 환경 설정';
  const testEnvConfigLabel = '테스트 환경 설정';
  const contrabassVerificationEnvKeys = [
    'TEST_PROVIDER_NAME',
    'TEST_PROJECT_NAME',
    'TEST_IMAGE_NAME',
    'TEST_STORAGE_BACKEND_NAME',
  ];
  const contrabassTestEnvKeys = [
    'TEST_GUEST_USERNAME',
    'TEST_GUEST_PASSWORD',
    'TEST_RESOURCE_PREFIX',
    'TEST_SSL_CERT_PATH',
  ];
  const contrabassEnvGroups = [
    {
      label: '🔐검증 환경',
      keys: contrabassVerificationEnvKeys,
    },
    {
      label: '⚙️테스트 환경',
      keys: contrabassTestEnvKeys,
    },
  ];

  function isContrabassSection(sectionNames) {
    return sectionNames.some(
      name => name.toLowerCase() === 'contrabass',
    );
  }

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

  function displayContrabassEnvValues(
    values,
    changedKeys = new Set(),
  ) {
    const keyWidth = Math.max(
      ...contrabassEnvGroups
        .flatMap(group => group.keys)
        .map(key => key.length),
      8,
    );

    for (const [groupIndex, group] of contrabassEnvGroups.entries()) {
      if (groupIndex > 0) {
        stdout.write('\n');
      }

      stdout.write(` ${group.label}\n`);

      for (const key of group.keys) {
        const value = values[key] ?? '';
        const valueColor = changedKeys.has(key)
          ? color.green
          : color.magenta;

        stdout.write(
          `   • ${key.padEnd(keyWidth)} : ${valueColor}${value}${color.reset}\n`,
        );
      }
    }
  }

  function displayEnvSection(
    contextLabel,
    values,
    changedKeys = new Set(),
    sectionNames = [],
  ) {
    stdout.write(`\n▶ ${contextLabel}\n`);
    stdout.write(
      `📌 현재 설정된 환경변수\n\n`,
    );

    if (isContrabassSection(sectionNames)) {
      displayContrabassEnvValues(values, changedKeys);
      return;
    }

    displayEnvValues(values, changedKeys);
  }

  function getTemplateDefaults(sectionNames) {
    if (!existsSync(envTemplatePath)) {
      return {};
    }

    const template = loadEnvSections(envTemplatePath);

    return collectSectionValues(
      template.sections,
      sectionNames,
    );
  }

  function hasConfiguredValues(
    values,
    defaultValues = {},
  ) {
    return Object.entries(values).some(([key, value]) => {
      const trimmed = String(value ?? '').trim();

      if (trimmed === '') {
        return false;
      }

      return trimmed !== String(defaultValues[key] ?? '').trim();
    });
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
      printEnvPromptGuide(promptLabel, {
        quitAction: '취소',
      });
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
        return BACK;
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

  async function confirmEnvSection(
    input,
    contextLabel,
    sectionNames,
    promptLabel,
    selectOptions = {},
    redraw,
    configureFromApi,
  ) {
    let showSelectionMenu = false;

    while (true) {
      let env = loadEnvSections(envPath);
      const sectionValues = collectSectionValues(
        env.sections,
        sectionNames,
      );

      const keepLabel = configureFromApi
        ? continueTestConfigLabel
        : keepEnvConfigLabel;
      const actions = configureFromApi
        ? [
          verificationEnvConfigLabel,
          testEnvConfigLabel,
          keepLabel,
        ]
        : [
          '새로운 설정 적용',
          keepLabel,
        ];
      const templateDefaults = getTemplateDefaults(sectionNames);
      const hasConfig = hasConfiguredValues(
        sectionValues,
        templateDefaults,
      );
      let action;

      if (hasConfig || configureFromApi || showSelectionMenu) {
        action = await select(
          input,
          actions,
          {
            ...selectOptions,
            menuGuide: configureFromApi
              ? printContrabassEnvSetupGuide
              : undefined,
            spacerAfterIndexes: configureFromApi
              ? [1]
              : [],
            spacerBeforeBackLabel: Boolean(configureFromApi),
            redraw: () => {
              redraw?.();
              displayEnvSection(
                contextLabel,
                sectionValues,
                new Set(),
                sectionNames,
              );
            },
          },
        );

        if (action === BACK) {
          return BACK;
        }
      } else {
        redraw?.();
        displayEnvSection(
          contextLabel,
          sectionValues,
          new Set(),
          sectionNames,
        );
        action = '새로운 설정 적용';
      }

      if (action === keepLabel) {
        if (!hasConfig) {
          redraw?.();
          displayEnvSection(
            contextLabel,
            sectionValues,
            new Set(),
            sectionNames,
          );
          stdout.write(
            `\n${color.red}❌ 설정된 환경변수가 없습니다. 검증 환경 설정 또는 테스트 환경 설정을 진행해 주세요.${color.reset}\n\n`,
          );
          await input.question('계속하려면 Enter를 누르세요...');
          continue;
        }

        return env;
      }

      const displayEnvState = (
        pendingValues = {},
        changedKeys = new Set(),
      ) => {
        redraw?.();
        displayEnvSection(
          contextLabel,
          {
            ...sectionValues,
            ...pendingValues,
          },
          changedKeys,
          sectionNames,
        );
      };

      let updates;
      if (action === verificationEnvConfigLabel) {
        try {
          updates = await configureFromApi(
            input,
            env,
            displayEnvState,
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
        const valuesToPrompt = (
          action === testEnvConfigLabel && configureFromApi
        )
          ? Object.fromEntries(
            contrabassTestEnvKeys.map(key => [
              key,
              sectionValues[key] ?? '',
            ]),
          )
          : sectionValues;

        updates = await promptEnvUpdates(
          input,
          valuesToPrompt,
          promptLabel,
          (currentValues, changedKeys) => {
            redraw?.();
            displayEnvSection(
              contextLabel,
              {
                ...sectionValues,
                ...currentValues,
              },
              changedKeys,
              sectionNames,
            );
          },
        );
      }

      if (updates === QUIT || updates === BACK) {
        showSelectionMenu = true;
        redraw?.();
        continue;
      }

      if (Object.keys(updates).length > 0) {
        updateEnvFile(envPath, updates);
      }

      env = loadEnvSections(envPath);
      const savedValues = collectSectionValues(
        env.sections,
        sectionNames,
      );
      const savedChangedKeys = new Set(
        Object.keys(updates)
          .filter(name => updates[name] !== sectionValues[name]),
      );

      stdout.write('\n');
      if (isContrabassSection(sectionNames)) {
        displayContrabassEnvValues(savedValues, savedChangedKeys);
      } else {
        displayEnvValues(savedValues, savedChangedKeys);
      }
      await sleep(3000);

      if (
        configureFromApi
        && (
          action === verificationEnvConfigLabel
          || action === testEnvConfigLabel
        )
      ) {
        showSelectionMenu = true;
        continue;
      }

      return env;
    }
  }
  function sleep(ms) {
    return new Promise(done => {
      setTimeout(done, ms);
    });
  }

  return {
    envPath,
    ensureEnvFile,
    loadEnv: () => loadEnvSections(envPath),
    confirmEnvSection,
  };
}

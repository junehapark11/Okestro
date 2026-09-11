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
  printEnvPromptGuide,
  printEnvPromptItem,
  printSelectMenu,
} from './utils/ui.mjs';

export function createEnvironmentManager(rootDir) {
  const playwrightConfigPath = resolve(rootDir, 'playwright.config.ts');
  const envPath = resolve(dirname(playwrightConfigPath), '.env');
  const envTemplatePath = resolve(rootDir, 'common', '.env.template');
  const excludedConfigKeys = new Set([
    'SCRIPT_VERSION',
  ]);
  const directEnvConfigLabel = '직접 입력';
  const keepEnvConfigLabel = '기존 설정 유지';
  const apiConfigLabel = 'API 목록에서 설정';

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
          apiConfigLabel,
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
      if (action === apiConfigLabel) {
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

  return {
    envPath,
    ensureEnvFile,
    loadEnv: () => loadEnvSections(envPath),
    confirmEnvSection,
  };
}

import {
  stdout,
} from 'node:process';

import {
  color,
  printSelectMenu,
} from './ui.mjs';

export const BACK = Symbol('back');
export const QUIT = Symbol('quit');

function sleep(ms) {
  return new Promise(done => {
    setTimeout(done, ms);
  });
}

export async function select(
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
    const answer = (await input.question(options.prompt ?? 'Select> ')).trim();
    const command = answer.toLowerCase();

    if (options.allowQuit && command === 'q') {
      return QUIT;
    }

    if (answer === '0' && options.backLabel) {
      return BACK;
    }

    if (options.allowBackCommand && command === 'b') {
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

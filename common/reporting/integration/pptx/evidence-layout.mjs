// TC 증적 이미지 → 슬라이드 페이지·좌표 배치 (순수 함수, EMU 단위)
import {
  isFinalShot,
} from '../evidence-images.mjs';

export const CAPTION_H = 190500;
const GAP = 114300;
const PAD = 57150;

/** 박스 안에 비율 유지로 맞추고 가운데 정렬 */
export function fitInBox(box, imgW, imgH) {
  const w = imgW > 0 ? imgW : 16;
  const h = imgH > 0 ? imgH : 9;
  const scale = Math.min(box.w / w, box.h / h);
  const cx = w * scale;
  const cy = h * scale;

  return {
    x: box.x + (box.w - cx) / 2,
    y: box.y + (box.h - cy) / 2,
    cx,
    cy,
  };
}

function inset(box, pad) {
  return {
    x: box.x + pad,
    y: box.y + pad,
    w: Math.max(0, box.w - pad * 2),
    h: Math.max(0, box.h - pad * 2),
  };
}

function chunk(list, size) {
  const out = [];

  for (let i = 0; i < list.length; i += size) {
    out.push(list.slice(i, i + size));
  }

  return out;
}

/** 이미지 + 아래 캡션 한 칸 */
function placeWithCaption(box, image, { alignTop = false } = {}) {
  const imageBox = {
    x: box.x,
    y: box.y,
    w: box.w,
    h: Math.max(0, box.h - CAPTION_H),
  };
  const pos = fitInBox(imageBox, image.width, image.height);

  if (alignTop) {
    pos.y = box.y;
  }

  return {
    image,
    ...pos,
    caption: {
      x: pos.x,
      y: pos.y + pos.cy,
      cx: pos.cx,
      cy: CAPTION_H,
    },
  };
}

/** 가로로 n칸 (증적 전용 페이지 — 제목 바로 아래부터 위쪽 정렬) */
function rowHorizontal(box, images, slots = images.length) {
  const w = (box.w - GAP * (slots - 1)) / slots;

  return images.map((image, i) => placeWithCaption({
    x: box.x + i * (w + GAP),
    y: box.y + GAP,
    w,
    h: box.h - GAP,
  }, image, { alignTop: true }));
}

const FAILURE_SHOT = /[-_](failure|fail)$/i;

export function isFailureShot(fileName) {
  return FAILURE_SHOT.test(String(fileName).replace(/\.(png|jpe?g)$/i, ''));
}

/**
 * 대표 이미지(첫 페이지) 고르기 — 뒤에서부터
 * FAIL: 실패 캡처 → 최종 결과 캡처 → 마지막 이미지
 * 그 외: 성공 캡처(실패 캡처 제외 최종 결과) → 마지막 이미지
 */
export function pickRepresentative(images, result) {
  const lastIndex = predicate => {
    for (let i = images.length - 1; i >= 0; i -= 1) {
      if (predicate(images[i].name)) {
        return i;
      }
    }

    return -1;
  };

  const candidates = result === 'FAIL'
    ? [isFailureShot, isFinalShot]
    : [name => isFinalShot(name) && !isFailureShot(name)];

  for (const predicate of candidates) {
    const index = lastIndex(predicate);

    if (index !== -1) {
      return index;
    }
  }

  return images.length - 1;
}

/**
 * 첫 페이지: 템플릿(시나리오·예상 결과 유지) 증적 칸에 최종 결과 캡처 1장
 * 이후 페이지: 증적 전용 페이지(본문 전체 폭)에 나머지를 촬영 순서대로 2장씩
 * 다른 배치(칸에 2장씩 + 페이지 복제, 겹쳐 배치)는 렌더링 비교에서 이미지가 작거나 가려져 채택하지 않음
 * @param {object[]} images  { name, width, height, ... } (표시 순서대로)
 * @param {{ cell: Box, body: Box }} geometry  cell=템플릿 증적 칸, body=증적 전용 페이지 영역
 * @param {string} [result]  PASS | FAIL | BLOCK — 대표 이미지 선택에 사용
 * @returns {{ kind: 'template'|'evidence', items: object[] }[]}
 */
export function layoutEvidencePages(images, geometry, result) {
  const cell = inset(geometry.cell, PAD);

  if (images.length === 0) {
    return [{
      kind: 'template',
      items: [],
    }];
  }

  const repIndex = pickRepresentative(images, result);
  const rest = images.filter((_, i) => i !== repIndex);
  const pages = [{
    kind: 'template',
    items: [placeWithCaption(cell, images[repIndex])],
  }];

  for (const group of chunk(rest, 2)) {
    pages.push({
      kind: 'evidence',
      items: rowHorizontal(geometry.body, group, group.length),
    });
  }

  return pages;
}

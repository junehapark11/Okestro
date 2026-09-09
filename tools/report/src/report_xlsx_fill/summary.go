package main

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"github.com/xuri/excelize/v2"
)

// 요약 시트: 기존 표(행 9–14)를 망별로 아래로 복제하고,
// 해당 제품 시트의 Result 열(COUNTIF $M$…)을 망별 열로 재지정한다.

var (
	reSheetCountIF = regexp.MustCompile(`(?i)(COUNTIF\('([^']+)'!\$)([A-Z]+)(\$\d+:\$)([A-Z]+)(\$\d+,)`)
	reLocalCell    = regexp.MustCompile(`(^|[^A-Z0-9_'!$])([A-Z]{1,3})(\d+)`)
)

func applyMultiEnvSummary(f *excelize.File, productSheet string, envNames []string) error {
	if len(envNames) <= 1 {
		return nil
	}
	sh := summarySheetName
	found := false
	for _, name := range f.GetSheetList() {
		if name == sh {
			found = true
			break
		}
	}
	if !found {
		return fmt.Errorf("요약 시트 없음: %s", sh)
	}

	blockH := summaryBlockEnd - summaryBlockStart + 1 // 6
	stride := blockH + summaryBlockGap                // 8

	// 첫 블록 제목에 망 표시 + COUNTIF 열 보정(첫 망=M)
	if err := retargetSummaryBlock(f, sh, summaryBlockStart, summaryBlockEnd, 0, productSheet, colResult, envNames[0]); err != nil {
		return err
	}

	for i := 1; i < len(envNames); i++ {
		dstStart := summaryBlockStart + i*stride
		if err := cloneSummaryBlock(f, sh, summaryBlockStart, summaryBlockEnd, dstStart); err != nil {
			return fmt.Errorf("요약 블록 복제(env=%s): %w", envNames[i], err)
		}
		resultCol := colResult + i
		if err := retargetSummaryBlock(f, sh, dstStart, dstStart+blockH-1, dstStart-summaryBlockStart, productSheet, resultCol, envNames[i]); err != nil {
			return err
		}
	}
	return nil
}

func cloneSummaryBlock(f *excelize.File, sheet string, srcStart, srcEnd, dstStart int) error {
	rowOffset := dstStart - srcStart
	maxCol := 12 // A–J 정도면 충분, 여유

	for r := srcStart; r <= srcEnd; r++ {
		dst := r + rowOffset
		if h, err := f.GetRowHeight(sheet, r); err == nil && h > 0 {
			_ = f.SetRowHeight(sheet, dst, h)
		}
		for c := 1; c <= maxCol; c++ {
			srcAxis := fmt.Sprintf("%s%d", colName(c), r)
			dstAxis := fmt.Sprintf("%s%d", colName(c), dst)

			if sid, err := f.GetCellStyle(sheet, srcAxis); err == nil && sid != 0 {
				_ = f.SetCellStyle(sheet, dstAxis, dstAxis, sid)
			}

			form, err := f.GetCellFormula(sheet, srcAxis)
			if err == nil && form != "" {
				adj := shiftFormulaRows(form, srcStart, srcEnd, rowOffset)
				if err := f.SetCellFormula(sheet, dstAxis, adj); err != nil {
					return err
				}
				continue
			}
			val, err := f.GetCellValue(sheet, srcAxis)
			if err != nil {
				continue
			}
			if strings.TrimSpace(val) == "" {
				_ = f.SetCellValue(sheet, dstAxis, nil)
			} else {
				_ = f.SetCellStr(sheet, dstAxis, val)
			}
		}
	}

	merges, err := f.GetMergeCells(sheet)
	if err != nil {
		return err
	}
	for _, m := range merges {
		start := m.GetStartAxis()
		end := m.GetEndAxis()
		sc, sr, err1 := excelize.CellNameToCoordinates(start)
		ec, er, err2 := excelize.CellNameToCoordinates(end)
		if err1 != nil || err2 != nil {
			continue
		}
		if sr < srcStart || er > srcEnd {
			continue
		}
		ns := fmt.Sprintf("%s%d", colName(sc), sr+rowOffset)
		ne := fmt.Sprintf("%s%d", colName(ec), er+rowOffset)
		_ = f.MergeCell(sheet, ns, ne)
	}
	return nil
}

// shiftFormulaRows: 요약 표 내부 상대 참조(C12 등)만 rowOffset 적용. 시트 절대참조($M$5)는 유지.
func shiftFormulaRows(formula string, srcStart, srcEnd, rowOffset int) string {
	return reLocalCell.ReplaceAllStringFunc(formula, func(m string) string {
		sub := reLocalCell.FindStringSubmatch(m)
		if len(sub) < 4 {
			return m
		}
		prefix, col, rowS := sub[1], sub[2], sub[3]
		row, err := strconv.Atoi(rowS)
		if err != nil {
			return m
		}
		// $M$5 형태는 prefix가 $ 이므로 스킵
		if strings.HasSuffix(prefix, "$") || strings.HasSuffix(prefix, "!") {
			return m
		}
		if row < srcStart || row > srcEnd {
			return m
		}
		return fmt.Sprintf("%s%s%d", prefix, col, row+rowOffset)
	})
}

func retargetSummaryBlock(f *excelize.File, sheet string, rowStart, rowEnd, _ int, productSheet string, resultCol int, envName string) error {
	// 제목 행(블록 첫 행)에 망 이름 표시
	titleAxis := fmt.Sprintf("B%d", rowStart)
	title, _ := f.GetCellValue(sheet, titleAxis)
	title = strings.TrimSpace(title)
	if title == "" {
		title = "▶︎ 통합테스트 현황"
	}
	// 기존 망 표기 제거 후 재부착
	if i := strings.Index(title, " ("); i >= 0 {
		title = strings.TrimSpace(title[:i])
	}
	_ = f.SetCellStr(sheet, titleAxis, fmt.Sprintf("%s (%s)", title, envName))

	resultLetter := colName(resultCol)
	for r := rowStart; r <= rowEnd; r++ {
		for c := 1; c <= 12; c++ {
			axis := fmt.Sprintf("%s%d", colName(c), r)
			form, err := f.GetCellFormula(sheet, axis)
			if err != nil || form == "" {
				continue
			}
			newForm := retargetCountIFColumn(form, productSheet, resultLetter)
			if newForm != form {
				if err := f.SetCellFormula(sheet, axis, newForm); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

// COUNTIF('productSheet'!$M$5:$M$999 → 해당 망 Result 열로 교체. 다른 제품 시트는 유지.
func retargetCountIFColumn(formula, productSheet, resultLetter string) string {
	return reSheetCountIF.ReplaceAllStringFunc(formula, func(m string) string {
		sub := reSheetCountIF.FindStringSubmatch(m)
		if len(sub) < 7 {
			return m
		}
		sheetName := sub[2]
		if sheetName != productSheet {
			return m
		}
		return sub[1] + resultLetter + sub[4] + resultLetter + sub[6]
	})
}

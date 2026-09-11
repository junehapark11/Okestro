package main

import (
	"fmt"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/xuri/excelize/v2"
)

var reSheetCountIF = regexp.MustCompile(`(?i)(COUNTIF\('([^']+)'!\$)([A-Z]+)(\$\d+:\$)([A-Z]+)(\$\d+,)`)

var productSummaryLabels = map[string][]string{
	"contrabass": {"CONTRABASS"},
	"viola":      {"VIOLA"},
	"ceph":       {"SDS+", "CEPH"},
}

func summaryBlockHeight() int {
	return summaryBlockEnd - summaryBlockStart + 1
}

func summaryBlockHasContent(f *excelize.File, sheet string, startRow int) bool {
	endRow := startRow + summaryBlockHeight() - 1
	for r := startRow; r <= endRow; r++ {
		for c := 1; c <= summaryCopyMaxCol; c++ {
			axis := fmt.Sprintf("%s%d", colName(c), r)
			form, err := f.GetCellFormula(sheet, axis)
			if err == nil && strings.TrimSpace(form) != "" {
				return true
			}
			val, err := f.GetCellValue(sheet, axis)
			if err == nil && strings.TrimSpace(val) != "" {
				return true
			}
		}
	}
	return false
}

func countSummaryEnvBlocks(f *excelize.File, sheet string, firstBlockStart int) int {
	stride := summaryBlockStride()
	count := 0
	for start := firstBlockStart; start <= 300; start += stride {
		if !summaryBlockHasContent(f, sheet, start) {
			break
		}
		count++
	}
	if count < 1 && summaryBlockHasContent(f, sheet, firstBlockStart) {
		return 1
	}
	return count
}

func summaryLastRow(blocks int) int {
	if blocks < 1 {
		blocks = 1
	}
	stride := summaryBlockStride()
	return summaryBlockStart + (blocks-1)*stride + summaryBlockHeight() - 1
}

func resolveCellAxis(f *excelize.File, sheet, axis string) string {
	if merges, err := f.GetMergeCells(sheet); err == nil {
		c, r, err := excelize.CellNameToCoordinates(axis)
		if err == nil {
			for _, m := range merges {
				sc, sr, err1 := excelize.CellNameToCoordinates(m.GetStartAxis())
				ec, er, err2 := excelize.CellNameToCoordinates(m.GetEndAxis())
				if err1 != nil || err2 != nil {
					continue
				}
				if c >= sc && c <= ec && r >= sr && r <= er {
					return m.GetStartAxis()
				}
			}
		}
	}
	return axis
}

func retargetCountIFColumn(formula, productSheet, resultLetter string) string {
	return reSheetCountIF.ReplaceAllStringFunc(formula, func(m string) string {
		sub := reSheetCountIF.FindStringSubmatch(m)
		if len(sub) < 7 {
			return m
		}
		if sub[2] != productSheet {
			return m
		}
		return sub[1] + resultLetter + sub[4] + resultLetter + sub[6]
	})
}

func resultColForSummaryBlock(blockIndex, envCount int) int {
	if envCount < 1 {
		envCount = 1
	}
	col := colResult + blockIndex
	maxCol := colResult + envCount - 1
	if col > maxCol {
		col = maxCol
	}
	return col
}

func retargetProductSummaryRow(dst *excelize.File, dstSheet string, row int, productSheet string, resultCol int) error {
	resultLetter := colName(resultCol)
	for c := 1; c <= summaryCopyMaxCol; c++ {
		axis := fmt.Sprintf("%s%d", colName(c), row)
		form, err := dst.GetCellFormula(dstSheet, axis)
		if err != nil || strings.TrimSpace(form) == "" {
			continue
		}
		newForm := retargetCountIFColumn(form, productSheet, resultLetter)
		if newForm != form {
			if err := dst.SetCellFormula(dstSheet, axis, newForm); err != nil {
				return err
			}
		}
	}
	return nil
}

func copySummaryRegionCells(src, dst *excelize.File, srcSheet, dstSheet string, rowStart, rowEnd, colStart, colEnd int) error {
	for r := rowStart; r <= rowEnd; r++ {
		for c := colStart; c <= colEnd; c++ {
			requested := fmt.Sprintf("%s%d", colName(c), r)
			srcAxis := resolveCellAxis(src, srcSheet, requested)
			if srcAxis != requested {
				continue
			}
			dstAxis := resolveCellAxis(dst, dstSheet, requested)

			form, err := src.GetCellFormula(srcSheet, srcAxis)
			if err == nil && strings.TrimSpace(form) != "" {
				if err := dst.SetCellFormula(dstSheet, dstAxis, form); err != nil {
					return err
				}
				continue
			}

			val, err := src.GetCellValue(srcSheet, srcAxis)
			if err != nil {
				continue
			}
			if strings.TrimSpace(val) == "" {
				_ = dst.SetCellValue(dstSheet, dstAxis, nil)
				continue
			}
			if f, perr := strconv.ParseFloat(val, 64); perr == nil {
				_ = dst.SetCellValue(dstSheet, dstAxis, f)
			} else {
				_ = dst.SetCellStr(dstSheet, dstAxis, val)
			}
		}
	}
	return nil
}

func findProductRowInBlock(f *excelize.File, sheet string, blockStart int, product string) (int, bool) {
	labels, ok := productSummaryLabels[product]
	if !ok {
		return 0, false
	}
	blockEnd := blockStart + summaryBlockHeight() - 1
	dataStart := blockStart + 2
	if dataStart > blockEnd {
		dataStart = blockStart
	}
	for r := dataStart; r <= blockEnd; r++ {
		for c := 1; c <= 5; c++ {
			v := strings.ToUpper(getCellContent(f, sheet, c, r))
			for _, label := range labels {
				if strings.Contains(v, strings.ToUpper(label)) {
					return r, true
				}
			}
		}
	}
	return 0, false
}

func syncFullSummaryFromSource(dst, src *excelize.File, product string) error {
	srcSummary, err := findSummarySheet(src)
	if err != nil {
		return err
	}
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}

	blocks := countSummaryEnvBlocks(src, srcSummary, summaryBlockStart)
	lastRow := summaryLastRow(blocks)

	if err := syncSummaryPresentationRange(src, dst, srcSummary, dstSummary, summaryMetaStart, lastRow, 1, summaryCopyMaxCol); err != nil {
		return fmt.Errorf("요약 서식 복사: %w", err)
	}
	if err := copySummaryRegionCells(src, dst, srcSummary, dstSummary, summaryMetaStart, lastRow, 1, summaryCopyMaxCol); err != nil {
		return fmt.Errorf("요약 데이터 복사: %w", err)
	}

	srcProductSheet, err := findProductSheet(src, product)
	if err != nil {
		return err
	}
	dstProductSheet, err := findProductSheet(dst, product)
	if err != nil {
		return err
	}
	srcPLayout := detectSheetLayout(src, srcProductSheet)

	stride := summaryBlockStride()
	for i := 0; i < blocks; i++ {
		blockStart := summaryBlockStart + i*stride
		dstRow, ok := findProductRowInBlock(dst, dstSummary, blockStart, product)
		if !ok {
			continue
		}
		resultCol := resultColForSummaryBlock(i, srcPLayout.envCount)
		if err := retargetProductSummaryRow(dst, dstSummary, dstRow, dstProductSheet, resultCol); err != nil {
			return fmt.Errorf("요약 COUNTIF 보정(block=%d): %w", i+1, err)
		}
	}
	return nil
}

func mergeSummaryForSecondaryProduct(dst, src *excelize.File, product string) error {
	srcSummary, err := findSummarySheet(src)
	if err != nil {
		return err
	}
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}
	srcProductSheet, err := findProductSheet(src, product)
	if err != nil {
		return err
	}
	dstProductSheet, err := findProductSheet(dst, product)
	if err != nil {
		return err
	}
	srcPLayout := detectSheetLayout(src, srcProductSheet)

	srcBlocks := countSummaryEnvBlocks(src, srcSummary, summaryBlockStart)
	if srcBlocks < 1 {
		srcBlocks = 1
	}
	stride := summaryBlockStride()
	blockH := summaryBlockHeight()

	for i := 0; i < srcBlocks; i++ {
		blockStart := summaryBlockStart + i*stride
		blockEnd := blockStart + blockH - 1

		if !summaryBlockHasContent(dst, dstSummary, blockStart) {
			if err := syncSummaryPresentationRange(src, dst, srcSummary, dstSummary, blockStart, blockEnd, 1, summaryCopyMaxCol); err != nil {
				return fmt.Errorf("요약 블록 서식(product=%s, block=%d): %w", product, i+1, err)
			}
			if err := copySummaryRegionCells(src, dst, srcSummary, dstSummary, blockStart, blockEnd, 1, summaryCopyMaxCol); err != nil {
				return fmt.Errorf("요약 블록 복사(product=%s, block=%d): %w", product, i+1, err)
			}
			dstRow, ok := findProductRowInBlock(dst, dstSummary, blockStart, product)
			if ok {
				resultCol := resultColForSummaryBlock(i, srcPLayout.envCount)
				if err := retargetProductSummaryRow(dst, dstSummary, dstRow, dstProductSheet, resultCol); err != nil {
					return fmt.Errorf("요약 COUNTIF 보정(product=%s, block=%d): %w", product, i+1, err)
				}
			}
		} else {
			srcRow, ok1 := findProductRowInBlock(src, srcSummary, blockStart, product)
			dstRow, ok2 := findProductRowInBlock(dst, dstSummary, blockStart, product)
			if !ok1 || !ok2 {
				fmt.Fprintf(os.Stderr, "⚠️  %s 요약: block %d 제품 행을 찾지 못함\n", product, i+1)
				continue
			}
			for _, row := range []int{blockStart, srcRow} {
				if err := syncSummaryPresentationRange(src, dst, srcSummary, dstSummary, row, row, 1, summaryCopyMaxCol); err != nil {
					return err
				}
				if err := copySummaryRegionCells(src, dst, srcSummary, dstSummary, row, row, 1, summaryCopyMaxCol); err != nil {
					return err
				}
			}
			resultCol := resultColForSummaryBlock(i, srcPLayout.envCount)
			if err := retargetProductSummaryRow(dst, dstSummary, dstRow, dstProductSheet, resultCol); err != nil {
				return fmt.Errorf("요약 COUNTIF 보정(product=%s, block=%d): %w", product, i+1, err)
			}
		}
	}
	return nil
}

func productSourceRank(p string) int {
	switch p {
	case "contrabass":
		return 1
	case "viola":
		return 2
	case "ceph":
		return 3
	default:
		return 9
	}
}

func sortProductSources(sources []productSource) []productSource {
	ordered := append([]productSource(nil), sources...)
	sort.Slice(ordered, func(i, j int) bool {
		return productSourceRank(ordered[i].product) < productSourceRank(ordered[j].product)
	})
	return ordered
}

func mergeAllSummaries(dst *excelize.File, sources []productSource) {
	ordered := sortProductSources(sources)
	if len(ordered) == 0 {
		return
	}

	primary := ordered[0]
	src, err := excelize.OpenFile(primary.path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  %s 요약 시트 병합 경고: xlsx 열기 실패: %v\n", primary.product, err)
		return
	}
	if err := syncFullSummaryFromSource(dst, src, primary.product); err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  %s 요약 시트 병합 경고: %v\n", primary.product, err)
	}
	_ = src.Close()

	for _, ps := range ordered[1:] {
		src, err := excelize.OpenFile(ps.path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "⚠️  %s 요약 시트 병합 경고: xlsx 열기 실패: %v\n", ps.product, err)
			continue
		}
		if err := mergeSummaryForSecondaryProduct(dst, src, ps.product); err != nil {
			fmt.Fprintf(os.Stderr, "⚠️  %s 요약 시트 병합 경고: %v\n", ps.product, err)
		}
		_ = src.Close()
	}
}

package main

import (
	"fmt"

	"github.com/xuri/excelize/v2"
)

func boolPtr(v bool) *bool       { return &v }
func stringPtr(v string) *string { return &v }

// prepareWorkbookForExcelRecalc clears stale formula cached values and asks
// Excel to full-recalculate on open. Summary COUNTIF etc. keep formulas;
// only stale <v> caches from the template are removed.
func prepareWorkbookForExcelRecalc(f *excelize.File) error {
	// Strip cached formula results so Excel must recompute (not show template/old values).
	if err := f.UpdateLinkedValue(); err != nil {
		return fmt.Errorf("UpdateLinkedValue: %w", err)
	}
	if err := f.SetCalcProps(&excelize.CalcPropsOptions{
		CalcMode:       stringPtr("auto"),
		FullCalcOnLoad: boolPtr(true),
		ForceFullCalc:  boolPtr(true),
	}); err != nil {
		return fmt.Errorf("SetCalcProps: %w", err)
	}
	return nil
}

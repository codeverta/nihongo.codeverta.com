package aichat

import "sort"

// sortStats returns the stats newest day first, then by source.
func sortStats(byKey map[[2]string]*DayStat) []DayStat {
	out := make([]DayStat, 0, len(byKey))
	for _, st := range byKey {
		out = append(out, *st)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Day != out[j].Day {
			return out[i].Day > out[j].Day
		}
		return out[i].Source < out[j].Source
	})
	return out
}

// Cost estimates the USD cost of st at the configured prices.
func (c Config) Cost(st DayStat) float64 {
	miss := st.PromptTokens - st.CacheHitTokens
	if miss < 0 {
		miss = 0
	}
	return (float64(miss)*c.PriceInputMissPerM + float64(st.CacheHitTokens)*c.PriceInputHitPerM + float64(st.CompletionTokens)*c.PriceOutputPerM) / 1e6
}

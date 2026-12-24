package cli

import (
	"cmp"
	"slices"
	"strings"
)

// didYouMean names up to three of the words that look like the given one.
func didYouMean(word string, words []string) string {
	type near struct {
		word string
		far  int
	}
	word = strings.ToLower(word)
	var found []near
	for _, w := range words {
		far := distance(word, w)
		if word != "" && strings.Contains(w, word) {
			far = 0 // "fzf" for "shell-fzf"
		}
		if far <= max(1, len(word)/3) {
			found = append(found, near{w, far})
		}
	}
	if len(found) == 0 {
		return ""
	}
	slices.SortStableFunc(found, func(a, b near) int { return cmp.Compare(a.far, b.far) })
	var names []string
	for _, n := range found[:min(3, len(found))] {
		names = append(names, n.word)
	}
	return ". Did you mean " + strings.Join(names, ", ") + "?"
}

// distance is the number of characters to add, remove or replace to get from a to b.
func distance(a, b string) int {
	row := make([]int, len(b)+1)
	for j := range row {
		row[j] = j
	}
	for i := range len(a) {
		diagonal := row[0]
		row[0] = i + 1
		for j := range len(b) {
			replace := diagonal
			if a[i] != b[j] {
				replace++
			}
			diagonal = row[j+1]
			row[j+1] = min(replace, row[j]+1, row[j+1]+1)
		}
	}
	return row[len(b)]
}

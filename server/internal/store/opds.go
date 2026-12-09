package store

import "context"

// CatalogSeries lists indexed series with at least one accessible publication.
// The same visibility rules apply to the series feed and to its acquisitions.
func (s *Store) CatalogSeries(ctx context.Context, userID int64) ([]string, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT b.series FROM books b
		WHERE b.missing_since IS NULL AND b.duplicate_of IS NULL AND TRIM(b.series) <> '' AND `+accessClause+`
		GROUP BY b.series ORDER BY b.series COLLATE NOCASE, b.series`, userID, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			return nil, err
		}
		out = append(out, name)
	}
	return out, rows.Err()
}

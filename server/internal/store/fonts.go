package store

import (
	"context"
	"errors"
)

// Font is an uploaded reading font (backlog B3.9), without its file.
type Font struct {
	ID        string `json:"id"`
	Family    string `json:"family"`
	Format    string `json:"format"`
	Size      int64  `json:"size"`
	CreatedAt int64  `json:"createdAt"`
}

// ErrFontExists is returned when the same file was uploaded before.
var ErrFontExists = errors.New("this font was uploaded already")

// Fonts lists the uploaded fonts by family.
func (s *Store) Fonts(ctx context.Context) ([]Font, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id, family, format, size, created_at FROM fonts ORDER BY family COLLATE NOCASE, created_at`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	fonts := []Font{}
	for rows.Next() {
		var f Font
		if err := rows.Scan(&f.ID, &f.Family, &f.Format, &f.Size, &f.CreatedAt); err != nil {
			return nil, err
		}
		fonts = append(fonts, f)
	}
	return fonts, rows.Err()
}

// AddFont stores an uploaded font.
func (s *Store) AddFont(ctx context.Context, f Font, data []byte) (Font, error) {
	f.Size = int64(len(data))
	f.CreatedAt = s.nowUnix()
	res, err := s.DB.ExecContext(ctx, `INSERT INTO fonts (id, family, format, size, data, created_at) VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT (id) DO NOTHING`, f.ID, f.Family, f.Format, f.Size, data, f.CreatedAt)
	if err != nil {
		return Font{}, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return Font{}, ErrFontExists
	}
	return f, nil
}

// FontFile returns a font and its file; sql.ErrNoRows when there's none.
func (s *Store) FontFile(ctx context.Context, id string) (Font, []byte, error) {
	var f Font
	var data []byte
	err := s.DB.QueryRowContext(ctx, `SELECT id, family, format, size, created_at, data FROM fonts WHERE id = ?`, id).
		Scan(&f.ID, &f.Family, &f.Format, &f.Size, &f.CreatedAt, &data)
	return f, data, err
}

// RemoveFont deletes a font; it reports whether there was one.
func (s *Store) RemoveFont(ctx context.Context, id string) (bool, error) {
	res, err := s.DB.ExecContext(ctx, `DELETE FROM fonts WHERE id = ?`, id)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n > 0, nil
}
